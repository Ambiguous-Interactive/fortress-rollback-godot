extends RefCounted

# Value: the survivors agree the frozen frame of a departed peer; fails_when=the survivors freeze at different frames or the match ends; why_new=coordinated drop; seam=none
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const Game = preload("res://tests/oracle/p2p_game.gd")
const FirstDrop = preload("res://addons/fortress_rollback/core/peer_drop_barrier.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"agreed_frame",
			"lagging_survivor",
			"held_match",
			"unconfirmed_fallback",
			"second_departure",
			"even_split_fails_closed",
			"minority_split_continues",
			"int_reason_keeps_the_explicit_path",
			"witnessed_death_commits",
			"split_witness_recovers",
			"false_witness_fails_closed",
			"mismatched_attestation_aborts",
			"unreported_window_certificate_is_refused",
			"common_peer_split_fails_before_the_certificate",
			"goodbye_certificate_keeps_the_explicit_path",
			"codec_round_trip",
			"conflicting_certificate",
			"stale_messages",
			"early_prepare",
			"skewed_roster_proposal_is_refused",
			"replayed_operation_is_refused",
			"journal_evicts_departed_members",
			"foreign_roster_commit_replay",
			"digest_derivation",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"agreed_frame":
			_agreed_frame(context)
		"lagging_survivor":
			_lagging_survivor(context)
		"held_match":
			_held_match(context)
		"unconfirmed_fallback":
			_unconfirmed_fallback(context)
		"second_departure":
			_second_departure(context)
		"even_split_fails_closed":
			_even_split_fails_closed(context)
		"minority_split_continues":
			_minority_split_continues(context)
		"int_reason_keeps_the_explicit_path":
			_int_reason_keeps_the_explicit_path(context)
		"witnessed_death_commits":
			_witnessed_death_commits(context)
		"split_witness_recovers":
			_split_witness_recovers(context)
		"false_witness_fails_closed":
			_false_witness_fails_closed(context)
		"mismatched_attestation_aborts":
			_mismatched_attestation_aborts(context)
		"unreported_window_certificate_is_refused":
			_unreported_window_certificate_is_refused(context)
		"common_peer_split_fails_before_the_certificate":
			_common_peer_split_fails_before_the_certificate(context)
		"goodbye_certificate_keeps_the_explicit_path":
			_goodbye_certificate_keeps_the_explicit_path(context)
		"codec_round_trip":
			_codec_round_trip(context)
		"conflicting_certificate":
			_conflicting_certificate(context)
		"stale_messages":
			_stale_messages(context)
		"early_prepare":
			_early_prepare(context)
		"skewed_roster_proposal_is_refused":
			_skewed_roster_proposal_is_refused(context)
		"replayed_operation_is_refused":
			_replayed_operation_is_refused(context)
		"journal_evicts_departed_members":
			_journal_evicts_departed_members(context)
		"foreign_roster_commit_replay":
			_foreign_roster_commit_replay(context)
		"digest_derivation":
			_digest_derivation(context)
	context.finish()


func _id(value: int, width: int = 8) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	result.resize(width)
	result[0] = value + 1
	return result


## A varying sample, so a prediction can disagree with the input that arrives later.
func _sample(player: int, frame: int) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray([0, 0, 0, 0])
	bytes.encode_s32(0, (frame % 7 + 1) * (player + 1))
	return bytes


## Peers with the lifecycle enabled, so a silent peer is detected by the timeout.
func _build(
	context: RefCounted,
	behavior: int,
	window: int = 8,
	count: int = 3,
	timeouts: Array[int] = [],
	barrier_timeout_us: int = 250000,
	replay_frames: int = 64,
	snapshot_bytes: int = 32,
) -> Dictionary:
	var peers: Array[Peer] = []
	var games: Array[RefCounted] = []
	for player: int in range(count):
		var config: Config = Config.new()
		config.player_count = count
		config.local_players = PackedInt32Array([player])
		config.input_width = 4
		config.neutral_input = PackedByteArray([0, 0, 0, 0])
		config.input_delay = 0
		config.max_prediction_frames = window
		config.history_slots = 9
		config.check_distance = 0
		config.sync_test = false
		config.max_snapshot_bytes = snapshot_bytes
		config.storage_budget_bytes = 1048576
		config.replay_max_frames = replay_frames
		var local: T.Message = T.Message.new()
		local.kind = T.Kind.SYNC_REQUEST
		local.sender_id = _id(player)
		local.connection_id = _id(player + 20)
		local.session_id = _id(90, 16)
		local.config.player_count = count
		local.config.input_width = 4
		local.config.input_delay = 0
		local.config.max_prediction = window
		local.config.desync_interval = 60
		local.config.neutral_input = config.neutral_input.duplicate()
		var roster: Array[PackedByteArray] = []
		for slot: int in range(count):
			roster.append(_id(slot))
		local.config.roster = roster
		var handshake: H.Options = H.Options.new()
		handshake.roundtrips = 1
		var input: I.Options = I.Options.new()
		var controls: L.Options = L.Options.new()
		controls.enabled = true
		controls.disconnect_notify_us = 100000
		controls.disconnect_timeout_us = timeouts[player] if player < timeouts.size() else 400000
		controls.keepalive_interval_us = 1000
		controls.quality_report_interval_us = 1000
		controls.disconnect_behavior = behavior
		controls.drop_barrier_timeout_us = barrier_timeout_us
		var game: RefCounted = Game.new(count)
		var peer: Peer = Peer.new()
		context.equal(peer.configure(config, local, game, handshake, input, controls), I.Code.OK, "configure mesh")
		peers.append(peer)
		games.append(game)
	var tokens: Array = []
	for player: int in range(peers.size()):
		var peer_tokens: Array[PackedByteArray] = []
		for remote: PackedByteArray in peers[player].peer_ids():
			peer_tokens.append(_id(remote[0] + player * 8, 16))
		tokens.append(peer_tokens)
	for index: int in range(peers.size()):
		context.equal(peers[index].begin(0, tokens[index]), I.Code.OK, "begin mesh")
	var mesh: Dictionary = { "peers": peers, "games": games, "now": 0, "cuts": { }, "unconfirmed": 0, "reasons": [], "count": count }
	for iteration: int in range(6):
		_deliver(context, mesh, _drain(mesh))
	return mesh


func _inputs(mesh: Dictionary, peer: int) -> Array[Driver.LocalInput]:
	var result: Array[Driver.LocalInput] = []
	var frame: int = mesh.peers[peer].status().current_frame
	result.append(Driver.LocalInput.new(peer, frame, _sample(peer, frame)))
	return result


## Collect the outgoing packets and the bounded event and transition inventories.
func _drain(mesh: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for source: int in range(mesh.peers.size()):
		for packet: Peer.Packet in mesh.peers[source].drain_outbox():
			var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
			result.append({ "from": source, "to": packet.to[0] - 1, "bytes": packet.bytes })
		mesh.peers[source].drain_transitions()
		for event: Dictionary in mesh.peers[source].drain_events():
			if event.kind == "peer_dropped":
				mesh.cuts[source] = event.frame
			elif event.kind == "peer_drop_unconfirmed":
				mesh.unconfirmed += 1
				mesh.reasons.append(event.reason)
				if mesh.has("drop_failures"):
					mesh.drop_failures.append({ "peer": source, "target": event.peer.hex_encode(), "reason": event.reason, "at_us": mesh.now })
	return result


func _deliver(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary], terminated: bool = false) -> void:
	for packet: Dictionary in packets:
		var code: int = mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now)
		if terminated and code == I.Code.TERMINATED:
			# A closed match refuses further packets.
			continue
		context.equal(code, I.Code.OK, "deliver encoded packet")


## Every peer advances and exchanges packets for the given frames.
func _play(context: RefCounted, mesh: Dictionary, frames: int, keep: bool = false, players: Array[int] = [], dropped: int = -1) -> void:
	var active: Array = []
	if players.is_empty():
		for index: int in range(mesh.peers.size()):
			active.append(index)
	else:
		active = players
	for frame: int in range(frames):
		mesh.now += 1000
		for index: int in active:
			context.equal(mesh.peers[index].step(mesh.now, _inputs(mesh, index)).code, Types.Code.OK, "advance peer")
		if not keep:
			for game: RefCounted in mesh.games:
				game.requests.clear()
		_deliver(context, mesh, _without_peer(_drain(mesh), dropped))
		_deliver(context, mesh, _without_peer(_drain(mesh), dropped))


## The packets of a departed peer never reach the survivors again.
func _without_peer(packets: Array[Dictionary], dropped: int) -> Array[Dictionary]:
	if dropped < 0:
		return packets
	var result: Array[Dictionary] = []
	for packet: Dictionary in packets:
		if packet.from == dropped or packet.to == dropped:
			continue
		result.append(packet)
	return result


## The departed peer goes silent while the survivors keep their own links alive.
func _leave(context: RefCounted, mesh: Dictionary, departed: int) -> void:
	for frame: int in range(3):
		mesh.now += 1000
		mesh.peers[departed].step(mesh.now, _inputs(mesh, departed))
		_deliver(context, mesh, _drain(mesh))


## The survivors keep their links alive until the silent peer reaches its timeout.
## The silent peer receives nothing more, so it stops answering and its links expire.
func _detect(
	context: RefCounted,
	mesh: Dictionary,
	survivors: Array[int],
	elapsed: int = 600000,
	deliver_acks: bool = true,
	alterations: Array[Dictionary] = [],
	injections: Array[Dictionary] = [],
	terminated: bool = false,
) -> void:
	var waited: int = 0
	var pending: Array[Dictionary] = injections.duplicate()
	while waited < elapsed:
		mesh.now += 1000
		waited += 1000
		for survivor: int in survivors:
			var polled: int = mesh.peers[survivor].poll(mesh.now)
			if terminated and polled == I.Code.TERMINATED:
				continue
			context.equal(polled, I.Code.OK, "poll the survivor")
		var packets: Array[Dictionary] = []
		for packet: Dictionary in _drain(mesh):
			if not survivors.has(packet.to) or not survivors.has(packet.from):
				# The departed peer receives nothing more and stops answering.
				continue
			packets.append(packet)
		if not deliver_acks:
			packets = _without_acks(packets, mesh.count)
		packets = _alter(context, mesh, packets, alterations)
		if not pending.is_empty() and _barrier_started(mesh, survivors):
			for injection: Dictionary in pending:
				_inject(context, mesh, injection)
			pending.clear()
		_deliver(context, mesh, packets, terminated)


## True once the survivors hold a coordinated drop barrier for the departed peer.
func _barrier_started(mesh: Dictionary, survivors: Array[int]) -> bool:
	for survivor: int in survivors:
		if mesh.peers[survivor]._drops.has_barrier(_id(2).hex_encode()):
			return true
	return false


## Deliver one altered copy of every barrier message that matches an alteration.
## A replaced message never reaches its recipient; an extra message is delivered beside it.
func _alter(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary], alterations: Array[Dictionary]) -> Array[Dictionary]:
	if alterations.is_empty():
		return packets
	var result: Array[Dictionary] = []
	for packet: Dictionary in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
		var matched: Dictionary = { }
		if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
			for alteration: Dictionary in alterations:
				if int(alteration["phase"]) == decoded.message.phase and int(alteration["stage"]) == decoded.message.stage:
					matched = alteration
					break
		if matched.is_empty():
			result.append(packet)
			continue
		for field: String in matched["fields"]:
			decoded.message.set(field, matched["fields"][field])
		var encoded: T.Result = Codec.encode(decoded.message, _limits(mesh.count))
		context.equal(encoded.code, T.Code.OK, "encode the altered barrier")
		var altered: Dictionary = { "from": packet.from, "to": packet.to, "bytes": encoded.bytes }
		if bool(matched.get("replace", false)):
			result.append(altered)
		else:
			result.append(packet)
			result.append(altered)
	return result


## Deliver one synthetic barrier message to a survivor. The carried roster
## digest defaults to the receiver's own derivation, so a forged-field message
## is refused by the rule it targets, not by an unreproducible roster.
func _inject(context: RefCounted, mesh: Dictionary, injection: Dictionary) -> void:
	var fields: Variant = injection["fields"]
	if fields is Callable:
		fields = fields.call()
	var receiver: int = int(injection["to"])
	var message: T.Message = T.Message.new()
	message.kind = T.Kind.DROP_BARRIER
	message.session_id = _id(90, 16)
	message.sender_id = _id(int(injection["from"]))
	message.connection_id = _id(int(injection["from"]) + 20)
	message.data = PackedByteArray([2, 3, 0])
	message.participants_digest = mesh.peers[receiver]._drops.live_roster_digest(mesh.peers[receiver])
	for field: String in fields:
		message.set(field, fields[field])
	var encoded: T.Result = Codec.encode(message, _limits(mesh.count))
	context.equal(encoded.code, T.Code.OK, "encode the injected barrier")
	context.equal(mesh.peers[receiver].receive(encoded.bytes, _id(int(injection["from"])), mesh.now), I.Code.OK, "deliver the injected barrier")


## The answer of a survivor carries the answer phase of the coordinated drop.
func _without_acks(packets: Array[Dictionary], count: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for packet: Dictionary in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(count))
		if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER and decoded.message.phase == 2:
			continue
		result.append(packet)
	return result


func _limits(count: int = 3) -> T.Limits:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = count
	limits.input_width = 4
	limits.max_packet_bytes = 65536
	limits.max_input_frames = 128
	return limits


## The frame every survivor froze the departed slot at.
func _cuts(mesh: Dictionary, survivors: Array[int]) -> Array[int]:
	var result: Array[int] = []
	for survivor: int in survivors:
		result.append(mesh.cuts.get(survivor, -1))
	return result


## The input rows the game actually simulated, keyed by frame.
func _rows(game: RefCounted) -> Dictionary:
	var result: Dictionary = { }
	for request: Dictionary in game.requests:
		if request.kind != "advance":
			continue
		var row: Array = []
		for input: Dictionary in request.inputs:
			row.append({ "bytes": input.bytes, "status": input.status })
		result[request.frame] = row
	return result


## The survivors agree one frame for the departed slot and keep the same frozen value.
func _agreed_frame(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	_detect(context, mesh, [0, 1])
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the first survivor publishes the drop")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the departure")
		context.equal(mesh.peers[survivor].status().reason, Types.Code.OK, "no terminal cause")
	# The survivors resimulate the frames after the agreed frame with the frozen value.
	_play(context, mesh, 4, true, [0, 1], 2)
	var rows_first: Dictionary = _rows(mesh.games[0])
	var rows_second: Dictionary = _rows(mesh.games[1])
	var cut: int = cuts[0]
	context.equal(rows_first.has(cut + 1), true, "the first survivor resimulates past the agreed frame")
	for frame: int in range(cut + 1, mini(rows_first.size(), rows_second.size())):
		context.equal(rows_first[frame][2].bytes, rows_second[frame][2].bytes, "the survivors simulate the same frozen value")
		context.equal(rows_first[frame][2].status, "disconnected", "the departed slot reports a disconnected status")
		context.equal(rows_second[frame][2].status, "disconnected", "the other survivor reports a disconnected status")


## A lagging confirmation frontier still freezes only after all retained target receipts.
func _lagging_survivor(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	# The second survivor stops stepping, so its confirmed frontier trails the first one.
	mesh.now += 1000
	mesh.peers[0].step(mesh.now, _inputs(mesh, 0))
	_detect(context, mesh, [0, 1])
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0], 8, "the cut includes every retained target receipt")
	context.equal(cuts[1], cuts[0], "the lagging survivor agrees the raised frame")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "complete history keeps the match running")


## The match holds while the survivors agree the frozen frame.
func _held_match(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	var held_frame: int = -1
	var held: int = 0
	var waited: int = 0
	while waited < 600000:
		mesh.now += 1000
		waited += 1000
		for survivor: int in [0, 1]:
			mesh.peers[survivor].poll(mesh.now)
		if held_frame < 0 and mesh.peers[0]._drops.has_barrier(_id(2).hex_encode()):
			held_frame = mesh.peers[0].status().current_frame
		for survivor: int in [0, 1]:
			var code: int = mesh.peers[survivor].step(mesh.now, _inputs(mesh, survivor)).code
			if held_frame >= 0 and code == Types.Code.PREDICTION_STALL:
				held += 1
				context.equal(mesh.peers[survivor].status().current_frame, held_frame, "the held match does not advance")
		var packets: Array[Dictionary] = []
		for packet: Dictionary in _drain(mesh):
			if packet.to == 2 or packet.from == 2:
				continue
			packets.append(packet)
		_deliver(context, mesh, packets)
	context.equal(held_frame >= 0, true, "the coordinated drop starts")
	context.equal(held > 0, true, "the match holds while the survivors agree")


## A barrier without every certificate ends before freezing any departed slot.
func _unconfirmed_fallback(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	# The answers never arrive, so the barrier reaches its timeout.
	_detect(context, mesh, [0, 1], 800000, false, [], [], true)
	context.equal(mesh.cuts.is_empty(), true, "an incomplete certificate cannot authorize any freeze")
	context.equal(mesh.unconfirmed > 0, true, "the survivors report the missing agreement")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.TERMINATED, "timeout fails closed")
		context.equal(mesh.peers[survivor]._core.frozen_frame(2), -1, "timeout leaves the target unfrozen")


## Same-component traffic only: cross-component packets never arrive.
func _deliver_partition(context: RefCounted, mesh: Dictionary, components: Array) -> void:
	var packets: Array[Dictionary] = _drain(mesh)
	for component: Array in components:
		var kept: Array[Dictionary] = []
		for packet: Dictionary in packets:
			if component.has(packet.from) and component.has(packet.to):
				kept.append(packet)
		_deliver(context, mesh, kept, true)


## The first and third peers keep their link while the link between the first
## and second survivor is cut, so each of them times the other out alone.
func _split(context: RefCounted, mesh: Dictionary, elapsed: int, alterations: Array[Dictionary] = [], injections: Array[Dictionary] = [], components: Array = [[0, 2]]) -> void:
	var waited: int = 0
	var pending: Array[Dictionary] = injections.duplicate()
	while waited < elapsed:
		mesh.now += 1000
		waited += 1000
		for player: int in range(mesh.peers.size()):
			if mesh.peers[player].status().lifecycle == Types.Lifecycle.TERMINATED:
				continue
			var polled: int = mesh.peers[player].poll(mesh.now)
			context.equal(polled, I.Code.OK, "poll the split peer")
		var packets: Array[Dictionary] = _alter(context, mesh, _drain(mesh), alterations)
		if not pending.is_empty() and _split_barrier_started(mesh):
			for injection: Dictionary in pending:
				_inject(context, mesh, injection)
			pending.clear()
		for packet: Dictionary in packets:
			# Only the components' own links deliver; the cut links stay silent.
			var kept: bool = false
			for component: Array in components:
				if component.has(packet.from) and component.has(packet.to):
					kept = true
					break
			if not kept:
				continue
			var code: int = mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now)
			if code == I.Code.TERMINATED:
				continue
			context.equal(code, I.Code.OK, "deliver the split packet")


## True once the first peer holds a coordinated drop barrier for the second.
func _split_barrier_started(mesh: Dictionary) -> bool:
	return mesh.peers[0]._drops.has_barrier(_id(1).hex_encode())


## A symmetric partition that outlives the disconnect timeout fails closed on
## both sides, before its certificate deadline, without freezing any slot or
## staging a certificate (wallstop/fortress-rollback#385).
func _even_split_fails_closed(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4, [400000, 400000, 400000, 400000], 400000)
	_play(context, mesh, 6, true)
	var waited: int = 0
	while waited < 500000:
		mesh.now += 1000
		waited += 1000
		for player: int in range(4):
			var polled: int = mesh.peers[player].poll(mesh.now)
			if polled != I.Code.OK:
				context.equal(polled, I.Code.TERMINATED, "the split peer stops by its own refusal")
		_deliver_partition(context, mesh, [[0, 1], [2, 3]])
	context.equal(mesh.cuts.is_empty(), true, "a split mesh freezes no departed slot")
	context.equal(mesh.unconfirmed, 4, "every component reports its refused certificate")
	context.equal(mesh.reasons.has("missing_quorum"), true, "the split names its missing quorum")
	for player: int in range(4):
		context.equal(mesh.peers[player].status().lifecycle, Types.Lifecycle.TERMINATED, "the split ends the match")
	context.equal(mesh.peers[0]._core.frozen_frame(2), -1, "the first component freezes no target")
	context.equal(mesh.peers[2]._core.frozen_frame(0), -1, "the other component freezes no target")


## The majority component continues without the departed peer while the
## minority component fails closed with its recorded reason
## (wallstop/fortress-rollback#385).
func _minority_split_continues(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 3, [400000, 400000, 400000], 400000)
	_play(context, mesh, 6, true)
	var waited: int = 0
	while waited < 500000:
		mesh.now += 1000
		waited += 1000
		for player: int in range(3):
			if mesh.peers[player].status().lifecycle == Types.Lifecycle.TERMINATED:
				continue
			var polled: int = mesh.peers[player].poll(mesh.now)
			if polled != I.Code.OK:
				context.equal(polled, I.Code.TERMINATED, "the split peer stops by its own refusal")
		_deliver_partition(context, mesh, [[0, 1]])
	context.equal(mesh.unconfirmed, 1, "only the minority component reports a refused certificate")
	context.equal(mesh.reasons.has("missing_quorum"), true, "the minority names its missing quorum")
	context.equal(mesh.peers[2].status().lifecycle, Types.Lifecycle.TERMINATED, "the minority component stops")
	# The majority component agrees one freeze and keeps playing without the departed slot.
	_play(context, mesh, 4, true, [0, 1], 2)
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the majority component publishes the drop")
	context.equal(cuts[1], cuts[0], "the majority survivors freeze the same frame")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the majority keeps playing")
	var rows_first: Dictionary = _rows(mesh.games[0])
	var rows_second: Dictionary = _rows(mesh.games[1])
	for frame: int in range(cuts[0] + 1, mini(rows_first.size(), rows_second.size())):
		context.equal(rows_first[frame][2].status, "disconnected", "the departed slot reports a disconnected status")
		context.equal(rows_first[frame][2].bytes, rows_second[frame][2].bytes, "the majority simulates the same frozen value")


## The majority component continues without the departed peer while the
## minority component fails closed with its recorded reason
## (wallstop/fortress-rollback#385).
func _int_reason_keeps_the_explicit_path(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4, [400000, 400000, 400000, 400000], 400000)
	_play(context, mesh, 6, true)
	var waited: int = 0
	while waited < 500000 and mesh.peers[0].status().lifecycle != Types.Lifecycle.TERMINATED:
		mesh.now += 1000
		waited += 1000
		for player: int in range(4):
			var polled: int = mesh.peers[player].poll(mesh.now)
			if polled != I.Code.OK:
				context.equal(polled, I.Code.TERMINATED, "the split peer stops by its own refusal")
		_deliver_partition(context, mesh, [[0, 1], [2, 3]])
	context.equal(mesh.peers[0].status().lifecycle, Types.Lifecycle.TERMINATED, "the split refused the automatic certificate")
	# An int reason is a goodbye or an explicit caller, never a timeout: the gate
	# must not trip even in a split mesh, so the literal stays tied to the
	# lifecycle's one timeout reason string.
	var target: int = mesh.peers[0].peer_ids().find(_id(3))
	context.equal(mesh.peers[0]._drops.observed(mesh.peers[0], target, 7), true, "an int reason stages the explicit certificate")
	context.equal(mesh.peers[0]._drops.has_barrier(_id(3).hex_encode()), true, "the explicit path opens the barrier")
	context.equal(mesh.reasons.count("missing_quorum"), 4, "only the timeout reasons trip the quorum gate")


## The shared parameters of the common-peer split: the second peer is fully
## isolated, so it fails closed with its missing quorum, and its parting
## goodbye lets the third peer hold the departure's barrier before the first
## peer's automatic timeout opens the witnessed certificate.
func _split_build(context: RefCounted) -> Dictionary:
	return _build(context, L.Disconnect.CONTINUE, 8, 3, [350000, 200000, 400000], 200000)


## A genuine single death commits with the surviving witness's attestation, and
## the wire carries that attestation on every certificate.
func _witnessed_death_commits(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	var wire_flags: Dictionary = { }
	var waited: int = 0
	while waited < 600000 and not (mesh.cuts.has(0) and mesh.cuts.has(1)):
		mesh.now += 1000
		waited += 1000
		for survivor: int in [0, 1]:
			context.equal(mesh.peers[survivor].poll(mesh.now), I.Code.OK, "poll the survivor")
		var packets: Array[Dictionary] = []
		for packet: Dictionary in _drain(mesh):
			if packet.to == 2 or packet.from == 2:
				# The departed peer receives nothing more and stops answering.
				continue
			packets.append(packet)
			var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
			if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
				wire_flags[[int(decoded.message.phase), int(decoded.message.stage)]] = int(decoded.message.witnessed)
		_deliver(context, mesh, packets)
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the first survivor publishes the drop")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	# The wire contract: only the two consumed report stages attest; prepares,
	# commits and committed acknowledgements send zero.
	for stage: Array in [[1, 0], [2, 1], [2, 2], [4, 0], [2, 3]]:
		context.equal(wire_flags.has(stage), true, "the witnessed drop travels through phase %s" % str(stage))
	context.equal(int(wire_flags.get([1, 0], -1)), 0, "the prepare sends no attestation")
	context.equal(int(wire_flags.get([2, 1], -1)), 1, "the window report attests the departure")
	context.equal(int(wire_flags.get([2, 2], -1)), 1, "the certificate attests the departure")
	context.equal(int(wire_flags.get([4, 0], -1)), 0, "the commit sends no attestation")
	context.equal(int(wire_flags.get([2, 3], -1)), 0, "the committed acknowledgement sends no attestation")
	var barrier: Variant = _barrier(mesh)
	context.equal(bool(barrier.automatic), true, "the timeout departure is automatic")
	context.equal(int(barrier.certificates.size()), 1, "exactly one survivor attested")
	context.equal(bool(barrier.certificates.values()[0]["witnessed"]), true, "the attesting survivor witnessed the departure")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the witnessed drop keeps the match running")
	context.equal(mesh.unconfirmed, 0, "the witnessed drop needs no fallback")
	# The survivors resimulate the frames after the agreed frame with the frozen value.
	_play(context, mesh, 4, true, [0, 1], 2)
	var rows_first: Dictionary = _rows(mesh.games[0])
	var rows_second: Dictionary = _rows(mesh.games[1])
	for frame: int in range(cuts[0] + 1, mini(rows_first.size(), rows_second.size())):
		context.equal(rows_first[frame][2].bytes, rows_second[frame][2].bytes, "the survivors simulate the same frozen value")
		context.equal(rows_first[frame][2].status, "disconnected", "the departed slot reports a disconnected status")


## The isolated second peer fails closed while the first and third peers agree
## one witnessed freeze for it and keep playing without its slot.
func _split_witness_recovers(context: RefCounted) -> void:
	var mesh: Dictionary = _split_build(context)
	_play(context, mesh, 6, true)
	_split(context, mesh, 700000)
	var cuts: Array[int] = _cuts(mesh, [0, 2])
	context.equal(mesh.peers[1].status().lifecycle, Types.Lifecycle.TERMINATED, "the isolated peer stops by its own refused certificate")
	context.equal(mesh.reasons, ["missing_quorum"], "only the isolated peer's own failure is recorded")
	context.equal(cuts[0] >= 0, true, "the first survivor freezes the isolated peer")
	context.equal(cuts[1], cuts[0], "the third peer freezes the same frame")
	var barrier: Variant = _barrier(mesh, 1)
	context.equal(int(barrier.certificates.size()), 1, "the third peer attested once")
	context.equal(bool(barrier.certificates.values()[0]["witnessed"]), true, "the attestation names its own latched departure")
	for survivor: int in [0, 2]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the majority keeps playing")
		context.equal(mesh.peers[survivor]._core.frozen_frame(1), cuts[0], "the isolated peer's slot is frozen at the agreed frame")
	# The survivors keep one confirmed history without the isolated slot.
	_play(context, mesh, 4, true, [0, 2], 1)
	var rows_first: Dictionary = _rows(mesh.games[0])
	var rows_third: Dictionary = _rows(mesh.games[2])
	for frame: int in range(cuts[0] + 1, mini(rows_first.size(), rows_third.size())):
		context.equal(rows_first[frame][1].bytes, rows_third[frame][1].bytes, "the survivors simulate the same frozen value")
		context.equal(rows_first[frame][1].status, "disconnected", "the isolated slot reports a disconnected status")


## A certificate whose every attestation is false cannot authorize an automatic
## freeze: the match ends with the recorded witness reason before any commit.
func _false_witness_fails_closed(context: RefCounted) -> void:
	var mesh: Dictionary = _split_build(context)
	_play(context, mesh, 6, true)
	var alterations: Array[Dictionary] = [
		{ "phase": 2, "stage": 1, "fields": { "witnessed": 0 }, "replace": true },
		{ "phase": 2, "stage": 2, "fields": { "witnessed": 0 }, "replace": true },
	]
	_split(context, mesh, 700000, alterations)
	context.equal(mesh.cuts.is_empty(), true, "an unwitnessed certificate freezes no slot")
	context.equal(mesh.reasons.count("missing_witness"), 2, "both survivors record the missing witness")
	for player: int in [0, 2]:
		context.equal(mesh.peers[player].status().lifecycle, Types.Lifecycle.TERMINATED, "the unwitnessed match ends")
		context.equal(mesh.peers[player]._core.frozen_frame(1), -1, "the isolated peer's slot stays unfrozen")
		context.equal(mesh.peers[player].status().reason, Types.Code.PROTOCOL_FAILED, "the terminal cause is the missing witness")


## An attestation that changes between a survivor's window report and its
## certificate is a conflicting report, so the match ends before any commit.
func _mismatched_attestation_aborts(context: RefCounted) -> void:
	var mesh: Dictionary = _split_build(context)
	_play(context, mesh, 6, true)
	var alterations: Array[Dictionary] = [{ "phase": 2, "stage": 1, "fields": { "witnessed": 0 }, "replace": true }]
	_split(context, mesh, 700000, alterations)
	context.equal(mesh.cuts.is_empty(), true, "a conflicting attestation freezes no slot")
	context.equal(mesh.reasons.has("conflicting_history"), true, "the survivors report the conflicting attestation")
	for player: int in [0, 2]:
		context.equal(mesh.peers[player].status().lifecycle, Types.Lifecycle.TERMINATED, "the mismatch ends the match")
		context.equal(mesh.peers[player]._core.frozen_frame(1), -1, "the isolated peer's slot stays unfrozen")


## A forged certificate of the current operation that names a latched departure.
func _forged_ready_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh, 1)
	fields["phase"] = 2
	fields["stage"] = 2
	fields["witnessed"] = 1
	return fields


## A certificate from a peer that never reported its own window is refused, so
## a lone attestation cannot complete the agreement without a report chain.
func _unreported_window_certificate_is_refused(context: RefCounted) -> void:
	var mesh: Dictionary = _split_build(context)
	_play(context, mesh, 6, true)
	# The third peer is still linked to the isolated second peer, so it has
	# observed no departure when the forged certificate arrives; it has not
	# reported its own window to the coordinator either.
	var injections: Array[Dictionary] = [{ "to": 0, "from": 2, "fields": _forged_ready_fields.bind(mesh) }]
	_split(context, mesh, 358000, [], injections)
	var barrier: Variant = _barrier(mesh, 1)
	context.equal(int(barrier.certificates.size()), 0, "the forged certificate is not counted")
	_split(context, mesh, 400000)
	var cuts: Array[int] = _cuts(mesh, [0, 2])
	context.equal(cuts[0] >= 0, true, "the genuine witness still completes the agreement")
	context.equal(cuts[1], cuts[0], "the survivors freeze the same frame")
	context.equal(mesh.reasons, ["missing_quorum"], "the forged certificate changed no agreement")
	for survivor: int in [0, 2]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the forged certificate")


## The issue's literal common-peer split: only the first-second link is cut,
## and the third peer observes no departure while its links stay healthy. No
## witness materializes, so the certificate never reaches certification and
## the match ends with the recorded answer-deadline reason, nothing frozen.
func _common_peer_split_fails_before_the_certificate(context: RefCounted) -> void:
	# The second peer outlives the window, so it never departs and the third
	# peer never observes a departure to attest.
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 3, [350000, 900000, 400000], 200000)
	_play(context, mesh, 6, true)
	_split(context, mesh, 800000, [], [], [[0, 2], [1, 2]])
	context.equal(mesh.cuts.is_empty(), true, "an unwitnessed split freezes no slot")
	context.equal(mesh.reasons, ["timeout", "timeout"], "the coordinator and the waiting survivor record their deadlines")
	for player: int in [0, 2]:
		context.equal(mesh.peers[player].status().lifecycle, Types.Lifecycle.TERMINATED, "the unwitnessed match ends")
		context.equal(mesh.peers[player]._core.frozen_frame(1), -1, "the connected peer's slot stays unfrozen")
	var barrier: Variant = _barrier(mesh, 1)
	context.equal(int(barrier.certificates.size()), 0, "no survivor certified the unwitnessed operation")
	context.equal(mesh.peers[1].status().lifecycle, Types.Lifecycle.RUNNING, "the connected second peer keeps running")


## A goodbye departure keeps its explicit path: the certificate commits even
## when no attestation names a latched departure.
func _goodbye_certificate_keeps_the_explicit_path(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	context.equal(mesh.peers[2].close(mesh.now, 7), I.Code.OK, "the departing peer says goodbye")
	_deliver(context, mesh, _drain(mesh), true)
	var alterations: Array[Dictionary] = [
		{ "phase": 2, "stage": 1, "fields": { "witnessed": 0 }, "replace": true },
		{ "phase": 2, "stage": 2, "fields": { "witnessed": 0 }, "replace": true },
	]
	_detect(context, mesh, [0, 1], 600000, true, alterations, [], true)
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the explicit departure freezes the slot")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	var barrier: Variant = _barrier(mesh)
	context.equal(bool(barrier.automatic), false, "the goodbye departure is not automatic")
	context.equal(bool(barrier.certificates.values()[0]["witnessed"]), false, "no survivor attested a latched departure")
	context.equal(mesh.reasons.has("missing_witness"), false, "the explicit path never asks for a witness")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the explicit departure keeps the match running")


## A departure after the owner of the lowest slot left still agrees one frame.
func _second_departure(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4)
	_play(context, mesh, 6, true)
	# The owner of the lowest slot leaves first, so the next departure has no owner of
	# the lowest surviving slot among the peers that are still in the match.
	_leave(context, mesh, 0)
	_detect(context, mesh, [1, 2, 3])
	for survivor: int in [1, 2, 3]:
		var first: Variant = mesh.peers[survivor]._drops.barrier(_id(0).hex_encode())
		context.equal(first.state, FirstDrop.COMMITTED, "the first operation commits at survivor %d" % survivor)
		context.equal(mesh.peers[survivor]._drops._commit_confirmed(mesh.peers[survivor], first), true, "every participant confirmed the first commit at survivor %d" % survivor)
	_leave(context, mesh, 1)
	_detect(context, mesh, [2, 3], 800000)
	var cuts: Array[int] = _cuts(mesh, [2, 3])
	context.equal(cuts[0] >= 0, true, "the second survivor publishes the drop")
	context.equal(cuts[1], cuts[0], "the remaining survivors freeze the same frame")
	context.equal(mesh.unconfirmed, 0, "both departures agree without a fallback")
	for survivor: int in [2, 3]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives both departures")


## The barrier message keeps its operation identity, its stage and its frozen value on the wire.
func _codec_round_trip(context: RefCounted) -> void:
	var limits: T.Limits = _limits()
	var message: T.Message = T.Message.new()
	message.kind = T.Kind.DROP_BARRIER
	message.phase = 2
	message.stage = 2
	message.reason = 3
	message.coordinator = 1
	message.coordinator_generation = 2
	message.operation = 7
	message.target_set_digest = 11
	message.participants_digest = 12
	message.cut = 42
	message.bound = 11
	message.available_through = 40
	message.cut_digest = 13
	message.chunk_index = 1
	message.chunk_count = 2
	message.witnessed = 1
	message.data = PackedByteArray([2, 3, 0])
	message.bytes = PackedByteArray([9, 8])
	var encoded: T.Result = Codec.encode(message, limits)
	context.equal(encoded.code, T.Code.OK, "encode the barrier")
	var decoded: T.Result = Codec.decode(encoded.bytes, limits)
	context.equal(decoded.code, T.Code.OK, "decode the barrier")
	context.equal(decoded.message.kind, T.Kind.DROP_BARRIER, "the barrier keeps its kind")
	context.equal(decoded.message.phase, 2, "the barrier keeps its phase")
	context.equal(decoded.message.stage, 2, "the barrier keeps its stage")
	context.equal(decoded.message.reason, 3, "the barrier keeps its reason")
	context.equal(decoded.message.coordinator, 1, "the barrier keeps its coordinator")
	context.equal(decoded.message.coordinator_generation, 2, "the barrier keeps the coordinator era")
	context.equal(decoded.message.operation, 7, "the barrier keeps its operation")
	context.equal(decoded.message.target_set_digest, 11, "the barrier keeps its target digest")
	context.equal(decoded.message.participants_digest, 12, "the barrier keeps its roster digest")
	context.equal(decoded.message.cut, 42, "the barrier keeps its cut")
	context.equal(decoded.message.bound, 11, "the barrier keeps its bound")
	context.equal(decoded.message.available_through, 40, "the barrier keeps its retained range")
	context.equal(decoded.message.cut_digest, 13, "the barrier keeps the frozen value's digest")
	context.equal(decoded.message.chunk_index, 1, "the barrier keeps its chunk index")
	context.equal(decoded.message.chunk_count, 2, "the barrier keeps its chunk count")
	context.equal(int(decoded.message.witnessed), 1, "the barrier keeps its departure attestation")
	context.equal(decoded.message.data, PackedByteArray([2, 3, 0]), "the barrier keeps its target list")
	context.equal(decoded.message.bytes, PackedByteArray([9, 8]), "the barrier keeps its frozen value")
	# An unknown phase, an unknown stage and a malformed target list are refused.
	var invalid: T.Message = T.Message.new()
	invalid.kind = T.Kind.DROP_BARRIER
	invalid.phase = 9
	invalid.operation = 1
	invalid.cut = 1
	invalid.bound = 0
	invalid.data = PackedByteArray([0, 0, 0])
	context.equal(Codec.encode(invalid, limits).code, T.Code.INVALID_MESSAGE, "an unknown phase is refused")
	var unknown_stage: T.Message = T.Message.new()
	unknown_stage.kind = T.Kind.DROP_BARRIER
	unknown_stage.phase = 1
	unknown_stage.stage = 7
	unknown_stage.operation = 1
	unknown_stage.cut = 1
	unknown_stage.bound = 0
	unknown_stage.data = PackedByteArray([0, 0, 0])
	context.equal(Codec.encode(unknown_stage, limits).code, T.Code.INVALID_MESSAGE, "an unknown stage is refused")
	var empty: T.Message = T.Message.new()
	empty.kind = T.Kind.DROP_BARRIER
	empty.phase = 1
	empty.operation = 1
	empty.cut = 1
	empty.bound = 0
	empty.data = PackedByteArray()
	context.equal(Codec.encode(empty, limits).code, T.Code.INVALID_MESSAGE, "an empty target list is refused")
	var unordered: T.Message = T.Message.new()
	unordered.kind = T.Kind.DROP_BARRIER
	unordered.phase = 1
	unordered.operation = 1
	unordered.cut = 1
	unordered.bound = 0
	unordered.data = PackedByteArray([2, 0, 0, 1, 0, 0])
	context.equal(Codec.encode(unordered, limits).code, T.Code.INVALID_MESSAGE, "an unordered target list is refused")
	# An attestation is one bit: an unknown witness value is refused on the wire.
	var forged: T.Message = T.Message.new()
	forged.kind = T.Kind.DROP_BARRIER
	forged.phase = 1
	forged.operation = 1
	forged.cut = 1
	forged.bound = 0
	forged.witnessed = 2
	forged.data = PackedByteArray([2, 0, 0])
	var encoded_forged: T.Result = Codec.encode(forged, limits)
	context.equal(encoded_forged.code, T.Code.INVALID_MESSAGE, "an unknown witness value is refused")
	# A roster digest is a 64-bit consistency check: a negative one is refused.
	var negative_roster: T.Message = T.Message.new()
	negative_roster.kind = T.Kind.DROP_BARRIER
	negative_roster.phase = 1
	negative_roster.operation = 1
	negative_roster.cut = 1
	negative_roster.bound = 0
	negative_roster.participants_digest = -1
	negative_roster.data = PackedByteArray([2, 0, 0])
	context.equal(Codec.encode(negative_roster, limits).code, T.Code.INVALID_MESSAGE, "a negative roster digest is refused")
	# The projection emits every barrier digest as an exact lowercase hex string.
	var projected: Dictionary = Codec.semantic_projection(message, limits).projection
	context.equal(projected["target_set_digest"], "b", "the target digest projects as exact lowercase hex")
	context.equal(projected["participants_digest"], "c", "the roster digest projects as exact lowercase hex")
	context.equal(projected["cut_digest"], "d", "the value digest projects as exact lowercase hex")


## A certificate that names another value ends the match instead of freezing divergent values.
func _conflicting_certificate(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	# The certificate of one survivor names another value.
	_detect(context, mesh, [0, 1], 600000, true, [{ "phase": 2, "stage": 2, "fields": { "cut_digest": 1 }, "replace": true }], [], true)
	context.equal(mesh.reasons.has("conflicting_history"), true, "the survivors report the conflicting history")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.TERMINATED, "the match ends instead of freezing divergent values")
		context.equal(mesh.peers[survivor].status().reason, Types.Code.PROTOCOL_FAILED, "the terminal cause is the conflicting history")


## The barrier of a departed peer, read when a message is built.
func _barrier(mesh: Dictionary, target: int = 2) -> Variant:
	return mesh.peers[0]._drops.barrier(_id(target).hex_encode())


## The operation identity of the current barrier and the target list it names.
func _identity_fields(mesh: Dictionary, target: int = 2) -> Dictionary:
	var barrier: Variant = _barrier(mesh, target)
	var era: int = barrier.generations[0]
	return {
		"phase": 1,
		"operation": barrier.operation,
		"target_set_digest": barrier.target_set_digest,
		"coordinator": barrier.coordinator,
		"coordinator_generation": barrier.coordinator_generation,
		"data": PackedByteArray([target, era & 255, (era >> 8) & 255]),
	}


## A prepare of an operation that already closed.
func _stale_operation_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh)
	fields["operation"] = int(fields["operation"]) - 1
	fields["target_set_digest"] = 0
	return fields


## A prepare of another connected era.
func _other_era_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh)
	var era: int = _barrier(mesh).generations[0]
	fields["data"] = PackedByteArray([2, (era + 1) & 255, (era >> 8) & 255])
	fields["cut"] = 2
	fields["cut_digest"] = 999
	return fields


## A prepare of another target set.
func _other_target_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh)
	fields["target_set_digest"] = int(fields["target_set_digest"]) + 1
	fields["cut"] = 2
	fields["cut_digest"] = 999
	return fields


## A proposal from a survivor that does not own the lowest surviving slot.
func _foreign_proposal_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh)
	fields["cut"] = 2
	fields["cut_digest"] = 999
	return fields


## A commit that names a frame the survivor never certified.
func _uncertified_commit_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh)
	fields["phase"] = 4
	fields["cut"] = 2
	fields["cut_digest"] = 5
	return fields


## A stale operation, a stale era and a commit without a certificate change nothing.
func _stale_messages(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	var injections: Array[Dictionary] = [
		# A stale operation.
		{ "to": 1, "from": 0, "fields": _stale_operation_fields.bind(mesh) },
		# A prepare of another connected era.
		{ "to": 1, "from": 0, "fields": _other_era_fields.bind(mesh) },
		# A prepare of another target set.
		{ "to": 1, "from": 0, "fields": _other_target_fields.bind(mesh) },
		# A proposal from a survivor that does not own the lowest surviving slot.
		{ "to": 0, "from": 1, "fields": _foreign_proposal_fields.bind(mesh) },
		# A commit without a certificate.
		{ "to": 1, "from": 0, "fields": _uncertified_commit_fields.bind(mesh) },
	]
	_detect(context, mesh, [0, 1], 600000, true, [{ "phase": 2, "stage": 2, "fields": { "cut_digest": 7 }, "replace": false }], injections)
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the first survivor publishes the drop")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	context.equal(mesh.unconfirmed, 0, "the stale messages change no agreement")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the stale messages")
	# The duplicated certificate never replaces the certified value.
	var proposer: Variant = mesh.peers[0]._drops.barrier(_id(2).hex_encode())
	context.equal(proposer.certificates.size(), 1, "the certificate is counted once")
	context.equal(int(proposer.certificates.values()[0]["digest"]), int(proposer.digest), "the certificate names the certified value")
	context.equal(int(proposer.certificates.values()[0]["cut"]), int(proposer.cut), "the certificate names the certified frame")
	context.equal(int(proposer.refused_proposals), 1, "the foreign prepare is counted once on the coordinator")
	context.equal(int(proposer.refused_cut), 2, "the refused prepare keeps its named cut")
	context.equal(int(proposer.refused_digest), 999, "the refused prepare keeps its named digest")
	context.equal(proposer.refused_reason, "coordinator", "the refused prepare names the coordinator gate")
	# The unauthorized commit never moves the certified frame of the survivor.
	var follower: Variant = mesh.peers[1]._drops.barrier(_id(2).hex_encode())
	context.equal(int(follower.cut), int(proposer.cut), "the survivor keeps the certified frame")


## A prepare that arrives before the survivor observes the departure is adopted.
func _early_prepare(context: RefCounted) -> void:
	# The second survivor notices the departure later, so the proposer's prepare
	# reaches it before it holds a barrier of its own.
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 3, [900000, 960000, 960000], 800000)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	_detect(context, mesh, [0, 1], 1800000)
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the first survivor publishes the drop")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	context.equal(mesh.unconfirmed, 0, "the early prepare agrees without a fallback")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the early prepare")


## A final-candidate proposal carrying a roster digest the receiver cannot reproduce.
func _skewed_roster_fields(mesh: Dictionary) -> Dictionary:
	var fields: Dictionary = _identity_fields(mesh)
	fields["participants_digest"] = int(mesh.peers[1]._drops.live_roster_digest(mesh.peers[1])) + 1
	fields["cut"] = 12
	fields["cut_digest"] = 999
	return fields


## A proposal whose survivor roster the receiving survivor cannot reproduce
## never joins the agreement: the skewed candidate is refused and the genuine
## proposal still completes the drop.
func _skewed_roster_proposal_is_refused(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	var injections: Array[Dictionary] = [{ "to": 1, "from": 0, "fields": _skewed_roster_fields.bind(mesh) }]
	_detect(context, mesh, [0, 1], 600000, true, [], injections)
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the genuine proposal still completes the drop")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	context.equal(mesh.unconfirmed, 0, "the skewed proposal changed no agreement")
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the skewed proposal")


## The identity fields of the closed operation, addressed to the departed target.
func _closed_operation_event(mesh: Dictionary, fields: Dictionary) -> Dictionary:
	var event: Dictionary = { }
	for field: String in ["operation", "target_set_digest", "coordinator", "coordinator_generation"]:
		event[field] = _identity_fields(mesh)[field]
	for field: String in fields:
		event[field] = fields[field]
	event["slots"] = _identity_fields(mesh)["data"]
	event["participants_digest"] = mesh.peers[1]._drops.live_roster_digest(mesh.peers[1])
	return event


## A replayed proposal or value of an operation that already closed is refused
## outright, before any local barrier state is consulted.
func _replayed_operation_is_refused(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	# The answers never arrive, so the operation closes without a certificate.
	_detect(context, mesh, [0, 1], 800000, false, [], [], true)
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.TERMINATED, "the operation closed without a certificate")
	var follower: Variant = mesh.peers[1]._drops.barrier(_id(2).hex_encode())
	# A replayed value chunk of the closed operation.
	var value: Dictionary = _closed_operation_event(mesh, { "phase": 3, "stage": 0, "chunk_index": 0, "chunk_count": 1, "bytes": PackedByteArray([1, 2, 3]) })
	mesh.peers[1]._drops.received(mesh.peers[1], 0, value)
	context.equal(int(follower.chunks.size()), 0, "the replayed value of the closed operation is refused")
	# A replayed donor plan of the closed operation.
	var plan: Dictionary = _closed_operation_event(mesh, { "phase": 1, "stage": 5, "cut": 12, "bound": 0, "bytes": PackedByteArray([0, 16, 0]) })
	mesh.peers[1]._drops.received(mesh.peers[1], 0, plan)
	context.equal(int(follower.history.first), -1, "the replayed plan of the closed operation is refused")


## The retransmission journal evicts a departed member's record on the next
## send sweep, while the live survivor keeps its own record and the abort
## still reaches it.
func _journal_evicts_departed_members(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 3)
	# The answers are held back, so the pending agreement still counts every
	# survivor when the second one leaves.
	_detect(context, mesh, [0, 1, 2], 420000, false)
	var barrier: Variant = mesh.peers[0]._drops.barrier(_id(3).hex_encode())
	context.equal(bool(barrier.sent_to.has(0)), true, "the journal holds the departed survivor's record")
	# The second survivor leaves while the pending agreement still counts it,
	# so the coordinator's abort send sweeps the journal before it touches any
	# destination.
	context.equal(mesh.peers[1].close(mesh.now, 7), I.Code.OK, "the second survivor says goodbye")
	_deliver(context, mesh, _drain(mesh), true)
	mesh.now += 2000
	# The abort may already have ended the match while the buffered reports
	# of the lost participant were delivered.
	mesh.peers[0].poll(mesh.now)
	_deliver(context, mesh, _drain(mesh), true)
	context.equal(mesh.reasons.has("participant_lost"), true, "the pending barrier names its lost participant")
	context.equal(bool(barrier.sent_to.has(0)), false, "the departed member's retransmission record is evicted")
	context.equal(bool(barrier.sent_to.has(1)), true, "the live survivor keeps its record")
	context.equal(barrier.sent_to.size() <= mesh.count, true, "the journal never exceeds the membership")


## A commit replay whose carried roster the receiver cannot reproduce emits no
## acknowledgement, while a legitimate replay still re-acknowledges.
func _foreign_roster_commit_replay(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	_detect(context, mesh, [0, 1])
	var cuts: Array[int] = _cuts(mesh, [0, 1])
	context.equal(cuts[0] >= 0, true, "the drop commits")
	var follower: Variant = mesh.peers[1]._drops.barrier(_id(2).hex_encode())
	var base: Dictionary = _identity_fields(mesh)
	base["phase"] = 4
	base["cut"] = cuts[0]
	base["cut_digest"] = int(follower.digest)
	base["slots"] = _identity_fields(mesh)["data"]
	base["participants_digest"] = int(mesh.peers[1]._drops.live_roster_digest(mesh.peers[1]))
	var before: int = int(follower.sent_to.get(0, { }).get("at", -1))
	var foreign: Dictionary = base.duplicate()
	foreign["participants_digest"] = int(base["participants_digest"]) + 1
	mesh.peers[1]._drops.received(mesh.peers[1], 0, foreign)
	context.equal(int(follower.sent_to.get(0, { }).get("at", -1)), before, "a foreign-roster commit replay emits no acknowledgement")
	mesh.now += 2000
	mesh.peers[1]._drops.received(mesh.peers[1], 0, base.duplicate())
	context.equal(int(follower.sent_to.get(0, { }).get("at", -1)) != before, true, "the honest replay still re-acknowledges")
	context.equal(mesh.peers[0].status().lifecycle, Types.Lifecycle.RUNNING, "the replays disturb no agreement")


# Value: protects=the digest derivation; fails_when=the constants, the FNV-1a order, the width bound or the packing change; why_new=only wire transport carried digests; seam=none
func _digest_derivation(context: RefCounted) -> void:
	var barrier: RefCounted = FirstDrop.new()
	# The barrier digest is the port's own fixed-seed FNV-1a variant: the running
	# value is masked to 62 bits and a zero result is remapped to one, because
	# digest zero marks the final-candidate prepare on the wire. It agrees port
	# peers only; upstream hash.rs keeps the standard 64-bit basis for cross-target
	# state checksums, and the game-owned 16-byte checksums stay opaque here.
	var vectors: Array = [
		["", 1469598103934665603],
		["00", 341477338225899417],
		["ff", 341469641644501940],
		["0102", 1902114437431939692],
		["0201", 1901158961827213558],
		["666f727472657373", 447133485197779841],
		["00000000000000000000000000000000", 2530503059389361219],
		["ffffffffffffffffffffffffffffffff", 353721662140830771],
		["000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f", 1113012454446153347],
	]
	for row: Array in vectors:
		var value: int = barrier._digest(row[0].hex_decode())
		context.equal(value, row[1], "the digest of %s stays pinned" % row[0])
		context.equal(value > 0 and value <= FirstDrop.DIGEST_MASK, true, "the digest of %s stays inside the non-zero 62-bit domain" % row[0])
	context.equal(vectors[0][1], FirstDrop.FNV_OFFSET, "empty bytes digest at the offset basis")
	context.equal(barrier._digest("5a".hex_decode()), 341571896225925563, "one byte follows the masked XOR-then-multiply formula")
	context.equal(barrier._digest("0102".hex_decode()) != barrier._digest("0201".hex_decode()), true, "the byte order changes the digest")
	context.equal(barrier._target_digest(PackedInt32Array([0, 1]), PackedInt32Array([0, 1])), 1796357202741231273, "the target digest pins its slot and era packing")
	context.equal(barrier._target_digest(PackedInt32Array([0, 1]), PackedInt32Array([1, 0])), 2129813608351706739, "the era order changes the target digest")
	context.equal(barrier._target_digest(PackedInt32Array([2]), PackedInt32Array([256])), 1725246234287035256, "the era packs its low byte first")
	context.equal(barrier._target_digest(PackedInt32Array([2]), PackedInt32Array([257])), 1724291858193937333, "the era packs its high byte second")
	context.equal(barrier._roster_digest(PackedStringArray(["0123456789abcdef", "fedcba9876543210"])), 3620463279973619663, "the roster digest pins its hex concatenation")
	context.equal(barrier._roster_digest(PackedStringArray(["fedcba9876543210", "0123456789abcdef"])), 610312884746888359, "the roster order changes the roster digest")
	context.equal(barrier._roster_digest(PackedStringArray(["0000000000000001"])), 2630583781839440528, "one identity digests its own bytes")
	context.equal(barrier._digest(PackedByteArray()), FirstDrop.FNV_OFFSET, "a derivation after every other stays at the basis")
