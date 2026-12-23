extends "res://tests/unit/test_peer_drop_barrier.gd"

# Value: protects=fixed barrier participants cannot silently shrink when two peers go silent together;
# fails_when=a survivor omits the second departure from the open certificate or freezes a partial cut;
# why_new=existing second-departure coverage is serial; seam=none
const Drop = preload("res://addons/fortress_rollback/core/peer_drop_barrier.gd")
const Reference = preload("res://tests/oracle/reference_game.gd")

const TARGETS: Array[int] = [3, 4]
const SURVIVORS: Array[int] = [0, 1, 2]
const SAME_STEP_SURVIVORS: Array[int] = [0, 1]
const SAME_STEP_TARGETS: Array[int] = [2, 3]
const LOWER_SURVIVORS: Array[int] = [2, 3]
const LOWER_TARGETS: Array[int] = [0, 1]
const BLOCKED_LINKS: Array[Vector2i] = [Vector2i(2, 1), Vector2i(3, 0)]


func cases() -> PackedStringArray:
	return PackedStringArray(
		["simultaneous_departure", "same_step_multi_drop_majority", "same_step_stale_answer_race", "same_step_lower_targets", "same_step_pre_digest_commit_ack"]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"same_step_multi_drop_majority":
			_same_step_multi_drop(context)
		"same_step_stale_answer_race":
			_same_step_stale_answer_race(context)
		"same_step_lower_targets":
			_same_step_lower_targets(context)
		"same_step_pre_digest_commit_ack":
			_same_step_pre_digest_commit_ack(context)
		_:
			_simultaneous_departure(context)
	context.finish()


func _simultaneous_departure(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 5, [], 250000, 64, 48)
	_play(context, mesh, 6, true)
	# Both departing peers finish their last exchanged frame, then go silent together.
	_leave(context, mesh, 3)
	_leave(context, mesh, 4)
	_wait_for_departures(context, mesh, 600000)
	for survivor: int in SURVIVORS:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.TERMINATED, "an overlapping departure ends the match explicitly")
		context.equal(mesh.peers[survivor].status().reason, Types.Code.PROTOCOL_FAILED, "the terminal cause is a protocol failure")
		for target: int in TARGETS:
			context.equal(mesh.peers[survivor]._core.frozen_frame(target), -1, "no survivor freezes a slot on an incomplete participant set")
			var barrier: Variant = mesh.peers[survivor]._drops.barrier(_id(target).hex_encode())
			context.equal(barrier == null or barrier.state != Drop.COMMITTED, true, "no overlapping certificate commits at survivor %d" % survivor)
	context.equal(mesh.reasons.count("participant_lost"), SURVIVORS.size(), "every survivor names the missing participant instead of a timeout")
	context.equal(mesh.cuts.is_empty(), true, "no survivor publishes a partial drop")


func _wait_for_departures(context: RefCounted, mesh: Dictionary, elapsed: int) -> void:
	var waited: int = 0
	while waited < elapsed:
		mesh.now += 1000
		waited += 1000
		for survivor: int in SURVIVORS:
			var polled: int = mesh.peers[survivor].poll(mesh.now)
			if polled == I.Code.TERMINATED:
				continue
			context.equal(polled, I.Code.OK, "poll a surviving peer")
		var packets: Array[Dictionary] = []
		for packet: Dictionary in _drain(mesh):
			if SURVIVORS.has(packet.to) and SURVIVORS.has(packet.from):
				packets.append(packet)
		_deliver(context, mesh, packets, true)


# Value: protects=two simultaneous target departures after asymmetric blocking agree both cuts and keep playing;
# fails_when=a pending barrier aborts on the jointly departing target or a survivor freezes a divergent cut;
# why_new=upstream same_step_multi_drop_after_asymmetric_block_commits_majority has no bounded local analogue; seam=none
func _same_step_multi_drop(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4, [], 250000, 64, 48)
	mesh["drop_events"] = { }
	mesh["reasons_by_peer"] = { }
	mesh["blocked_drops"] = { }
	mesh["barrier_wire"] = []
	mesh["blocked"] = false
	_play(context, mesh, 6, true)
	# Asymmetric one-way links cut the targets' inputs from one survivor each before the drop.
	_play_same_step(context, mesh, 6, [0, 1, 2, 3], true)
	for from_to: Vector2i in BLOCKED_LINKS:
		var key: String = "%d->%d" % [from_to.x, from_to.y]
		context.equal(int(mesh.blocked_drops.get(key, 0)) > 0, true, "the asymmetric link %s really dropped packets before the drop" % key)
	# Both targets depart in the same service turn; the links heal before their goodbyes are delivered.
	mesh.now += 1000
	for target: int in SAME_STEP_TARGETS:
		context.equal(mesh.peers[target].close(mesh.now, 7), I.Code.OK, "a same-step target says goodbye")
	mesh["blocked"] = false
	_deliver_same_step(context, mesh, _drain_same_step(mesh), true)
	_service_survivors(context, mesh, 700000, true)
	for survivor: int in SAME_STEP_SURVIVORS:
		var status: Types.Status = mesh.peers[survivor].status()
		context.equal(status.lifecycle, Types.Lifecycle.RUNNING, "survivor %d keeps running after both departures" % survivor)
		context.equal(status.reason, Types.Code.OK, "survivor %d has no terminal cause" % survivor)
	context.equal(mesh.unconfirmed, 0, "both same-step certificates agree without a fallback")
	context.equal(mesh.reasons, [], "both same-step certificates leave no unconfirmed reason")
	var cuts: Dictionary = { }
	var values: Dictionary = { }
	var digests: Dictionary = { }
	for target: int in SAME_STEP_TARGETS:
		var key: String = _id(target).hex_encode()
		var first: Drop.Barrier = mesh.peers[SAME_STEP_SURVIVORS[0]]._drops.barrier(key)
		context.equal(first != null, true, "the first survivor owns the target %d barrier" % target)
		if first == null:
			continue
		cuts[target] = first.cut
		values[target] = first.value
		digests[target] = first.digest
		context.equal(first.state, Drop.COMMITTED, "the target %d barrier commits" % target)
		context.equal(first.cut >= 0, true, "the target %d barrier agrees a real frame" % target)
		context.equal(first.value, _sample(target, first.cut), "the target %d certificate carries its original frozen sample" % target)
		for survivor: int in SAME_STEP_SURVIVORS:
			var peer: Peer = mesh.peers[survivor]
			var barrier: Drop.Barrier = peer._drops.barrier(key)
			context.equal(barrier != null and barrier.state == Drop.COMMITTED, true, "survivor %d commits target %d" % [survivor, target])
			if barrier == null:
				continue
			context.equal(barrier.cut, cuts[target], "survivor %d agrees target %d cut" % [survivor, target])
			context.equal(barrier.value, values[target], "survivor %d agrees target %d certified value" % [survivor, target])
			context.equal(barrier.digest, digests[target], "survivor %d agrees target %d certificate digest" % [survivor, target])
			context.equal(peer._core.frozen_frame(target), cuts[target], "survivor %d freezes target %d at the agreed cut" % [survivor, target])
			context.equal(
				mesh.drop_events.get("%d:%d" % [survivor, target], []),
				[cuts[target]],
				"survivor %d emits one certified peer_dropped event for target %d" % [survivor, target],
			)
	context.equal(cuts.get(SAME_STEP_TARGETS[0], -1), cuts.get(SAME_STEP_TARGETS[1], -2), "both slots freeze at the same agreed cut")
	var commits: Dictionary = { }
	for packet: Dictionary in mesh.barrier_wire:
		if int(packet["phase"]) != Drop.Phase.COMMIT:
			continue
		var slot: int = int(packet["slots"][0]) if not packet["slots"].is_empty() else -1
		commits[slot] = packet
	for target: int in SAME_STEP_TARGETS:
		context.equal(commits.has(target), true, "target %d commits through a real encoded COMMIT packet" % target)
		if commits.has(target) and cuts.has(target):
			context.equal(int(commits[target]["cut"]), cuts[target], "target %d COMMIT names its agreed cut" % target)
			context.equal(int(commits[target]["cut_digest"]), digests.get(target, 0), "target %d COMMIT names its certified value" % target)
	# Play several confirmed frames after the drop while both departed slots stay frozen.
	var before: Array[int] = []
	for survivor: int in SAME_STEP_SURVIVORS:
		before.append(mesh.peers[survivor].status().current_frame)
	_play_same_step(context, mesh, 12, SAME_STEP_SURVIVORS, false)
	var shared: int = mini(mesh.peers[0].status().confirmed_frame, mesh.peers[1].status().confirmed_frame)
	var latest_cut: int = maxi(int(cuts.get(SAME_STEP_TARGETS[0], -1)), int(cuts.get(SAME_STEP_TARGETS[1], -1)))
	for survivor: int in SAME_STEP_SURVIVORS:
		var status: Types.Status = mesh.peers[survivor].status()
		context.equal(status.lifecycle, Types.Lifecycle.RUNNING, "survivor %d keeps running after the dropped frames" % survivor)
		context.equal(status.current_frame, before[SAME_STEP_SURVIVORS.find(survivor)] + 12, "survivor %d advances every post-drop frame" % survivor)
		context.equal(status.confirmed_frame > latest_cut, true, "survivor %d confirms gameplay past both agreed cuts" % survivor)
	context.equal(shared >= latest_cut + 4, true, "both survivors confirm several frames after the drop")
	_compare_original_history(context, mesh, cuts, shared)
	context.equal(mesh.unconfirmed, 0, "post-drop gameplay leaves every certificate certified")
	context.equal(mesh.reasons, [], "post-drop gameplay records no unconfirmed reason")


func _compare_original_history(context: RefCounted, mesh: Dictionary, cuts: Dictionary, shared: int) -> void:
	var reference: RefCounted = Reference.new(4, 2)
	var expected_states: Dictionary = { }
	var expected_rows: Dictionary = { }
	for frame: int in range(shared):
		var row: Array[Dictionary] = []
		for slot: int in range(4):
			var frozen: bool = SAME_STEP_TARGETS.has(slot) and frame > int(cuts.get(slot, -1))
			row.append({ "player": slot, "bytes": _sample(slot, int(cuts[slot]) if frozen else frame).hex_encode(), "status": "disconnected" if frozen else "confirmed" })
		context.equal(reference.advance(row), "", "the independent original history advances at frame %d" % frame)
		expected_states[frame] = reference.bytes().hex_encode()
		expected_rows[frame] = row
	var compared_replays: int = 0
	for survivor: int in SAME_STEP_SURVIVORS:
		var states: Dictionary = { }
		for request: Dictionary in mesh.games[survivor].requests:
			if request.kind == "advance":
				states[request.frame] = request.state_bytes
		var rows: Dictionary = _rows(mesh.games[survivor])
		var replay: RefCounted = mesh.peers[survivor].replay()
		for frame: int in range(shared):
			context.equal(states.get(frame, ""), expected_states[frame], "survivor %d preserves the canonical original state at frame %d" % [survivor, frame])
			if rows.has(frame):
				for slot: int in range(4):
					context.equal(
						rows[frame][slot].bytes,
						expected_rows[frame][slot].bytes,
						"survivor %d simulates the original or frozen sample at frame %d slot %d" % [survivor, frame, slot],
					)
					if SAME_STEP_TARGETS.has(slot) and frame > int(cuts.get(slot, -1)):
						context.equal(rows[frame][slot].status, "disconnected", "survivor %d reports the departed slot %d disconnected at frame %d" % [survivor, slot, frame])
			var inputs: Variant = replay.inputs(frame)
			if inputs == null:
				continue
			compared_replays += 1
			for slot: int in range(4):
				context.equal(
					inputs.read(slot).bytes.hex_encode(),
					expected_rows[frame][slot].bytes,
					"survivor %d confirms the original or frozen input at frame %d slot %d" % [survivor, frame, slot],
				)
	context.equal(compared_replays > 0, true, "both survivors retain their confirmed replay history")


func _play_same_step(context: RefCounted, mesh: Dictionary, frames: int, active: Array[int], blocked: bool) -> void:
	mesh["blocked"] = blocked
	for _frame: int in range(frames):
		mesh.now += 1000
		for index: int in active:
			var stepped: Driver.StepResult = mesh.peers[index].step(mesh.now, _inputs(mesh, index))
			context.equal(stepped.code in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "advance same-step peer %d" % index)
		for _turn: int in range(2):
			_deliver_same_step(context, mesh, _drain_same_step(mesh), true)


func _service_survivors(
	context: RefCounted,
	mesh: Dictionary,
	elapsed: int,
	stop_on_drop: bool,
	survivors: Array[int] = SAME_STEP_SURVIVORS,
	targets: Array[int] = SAME_STEP_TARGETS,
) -> void:
	var waited: int = 0
	while waited < elapsed:
		var terminated: bool = false
		var complete: bool = true
		for survivor: int in survivors:
			if mesh.peers[survivor].status().lifecycle == Types.Lifecycle.TERMINATED:
				terminated = true
			for target: int in targets:
				if not mesh.peers[survivor]._drops.is_dropped(_id(target).hex_encode()):
					complete = false
		if terminated or (stop_on_drop and complete):
			for _turn: int in range(2):
				_deliver_same_step(context, mesh, _drain_same_step(mesh), true)
			_drain_same_step(mesh)
			return
		mesh.now += 1000
		waited += 1000
		for survivor: int in survivors:
			var polled: int = mesh.peers[survivor].poll(mesh.now)
			if polled != I.Code.OK:
				context.equal(polled, I.Code.TERMINATED, "a same-step survivor stops only by its own refusal")
		for _turn: int in range(3):
			_deliver_same_step(context, mesh, _drain_same_step(mesh), true)


func _drain_same_step(mesh: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for source: int in range(mesh.peers.size()):
		for packet: Peer.Packet in mesh.peers[source].drain_outbox():
			var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
			if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
				mesh.barrier_wire.append(
					{
						"from": source,
						"to": packet.to[0] - 1,
						"phase": decoded.message.phase,
						"stage": decoded.message.stage,
						"cut": decoded.message.cut,
						"cut_digest": decoded.message.cut_digest,
						"slots": decoded.message.data.duplicate(),
					}
				)
			result.append({ "from": source, "to": packet.to[0] - 1, "bytes": packet.bytes })
		mesh.peers[source].drain_transitions()
		for event: Dictionary in mesh.peers[source].drain_events():
			if event.kind == "peer_dropped":
				var key: String = "%d:%d" % [source, event.peer[0] - 1]
				if not mesh.drop_events.has(key):
					mesh.drop_events[key] = []
				mesh.drop_events[key].append(event.frame)
			elif event.kind == "peer_drop_unconfirmed":
				mesh.unconfirmed += 1
				mesh.reasons.append(event.reason)
				if not mesh.reasons_by_peer.has(source):
					mesh.reasons_by_peer[source] = []
				mesh.reasons_by_peer[source].append(event.reason)
	return result


func _deliver_same_step(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary], terminated: bool) -> void:
	for packet: Dictionary in packets:
		if bool(mesh.get("blocked", false)) and BLOCKED_LINKS.has(Vector2i(int(packet.from), int(packet.to))):
			var key: String = "%d->%d" % [packet.from, packet.to]
			mesh.blocked_drops[key] = int(mesh.blocked_drops.get(key, 0)) + 1
			continue
		var code: int = mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now)
		if terminated and code == I.Code.TERMINATED:
			continue
		context.equal(code, I.Code.OK, "deliver same-step encoded packet from %d to %d" % [packet.from, packet.to])


# Value: protects=an unanswered barrier rebuilt for a joint departure discards stale pre-digest answers; fails_when=an old-roster report blocks the roster correction;
# why_new=a prepare sent before the second departure can return an old-roster answer; seam=none
func _same_step_stale_answer_race(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4, [], 250000, 64, 48)
	mesh["drop_events"] = { }
	mesh["reasons_by_peer"] = { }
	mesh["blocked_drops"] = { }
	mesh["barrier_wire"] = []
	mesh["blocked"] = false
	_play(context, mesh, 6, true)
	mesh.now += 1000
	var turn: int = mesh.now
	for target: int in SAME_STEP_TARGETS:
		context.equal(mesh.peers[target].close(turn, 7), I.Code.OK, "old-roster target says goodbye")
	var farewells: Array[Dictionary] = _drain_same_step(mesh)
	var g2_0: Dictionary = _first_same_step_packet(context, farewells, 2, 0, T.Kind.GOODBYE)
	var g2_1: Dictionary = _first_same_step_packet(context, farewells, 2, 1, T.Kind.GOODBYE)
	var g3_0: Dictionary = _first_same_step_packet(context, farewells, 3, 0, T.Kind.GOODBYE)
	var g3_1: Dictionary = _first_same_step_packet(context, farewells, 3, 1, T.Kind.GOODBYE)
	context.equal(mesh.peers[0].receive(g2_0.bytes, _id(2), turn), I.Code.OK, "survivor 0 observes the first target")
	var stale_prepare: Dictionary = _first_same_step_packet(context, _drain_same_step(mesh), 0, 1, T.Kind.DROP_BARRIER, Drop.Phase.PREPARE)
	context.equal(mesh.peers[1].receive(stale_prepare.bytes, _id(0), turn), I.Code.OK, "survivor 1 buffers the stale prepare before any observation")
	context.equal(mesh.peers[1].receive(g2_1.bytes, _id(2), turn), I.Code.OK, "survivor 1 observes only the first target")
	var old_report: Dictionary = _first_same_step_packet(context, _drain_same_step(mesh), 1, 0, T.Kind.DROP_BARRIER, Drop.Phase.REPORT, Drop.Stage.INVENTORY)
	context.equal(mesh.peers[0].receive(old_report.bytes, _id(1), turn), I.Code.OK, "survivor 0 accepts the old-roster report")
	var key2: String = _id(2).hex_encode()
	var key3: String = _id(3).hex_encode()
	var first_barrier: Drop.Barrier = mesh.peers[0]._drops.barrier(key2)
	context.equal(first_barrier.answers.size(), 1, "old-roster report reached the unanswered barrier")
	_drain_same_step(mesh)
	context.equal(mesh.peers[0].receive(g3_0.bytes, _id(3), turn), I.Code.OK, "survivor 0 observes the second target in the same turn")
	first_barrier = mesh.peers[0]._drops.barrier(key2)
	context.equal(first_barrier.answers.is_empty(), true, "same-turn rebuild discards the stale pre-digest answer")
	context.equal(first_barrier.state, Drop.PENDING, "stale answer does not fail the target barrier")
	var rebuilt_wire: Array[Dictionary] = _drain_same_step(mesh)
	_first_same_step_packet(context, rebuilt_wire, 0, 1, T.Kind.DROP_BARRIER, Drop.Phase.PREPARE, -1, 2, first_barrier.roster_digest)
	context.equal(mesh.peers[1].receive(g3_1.bytes, _id(3), turn), I.Code.OK, "survivor 1 observes the second target in the same turn")
	var second_barrier: Drop.Barrier = mesh.peers[1]._drops.barrier(key2)
	context.equal(second_barrier.roster_digest, first_barrier.roster_digest, "both survivors derive the same rebuilt roster digest")
	context.equal(mesh.peers[0]._drops.barrier(key3) != null, true, "the second target barrier opened")
	for packet: Dictionary in rebuilt_wire:
		if SAME_STEP_SURVIVORS.has(int(packet.from)) and SAME_STEP_SURVIVORS.has(int(packet.to)):
			context.equal(mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), turn), I.Code.OK, "deliver the rebuilt same-turn prepare")
	_service_survivors(context, mesh, 700000, true)
	for survivor: int in SAME_STEP_SURVIVORS:
		var status: Types.Status = mesh.peers[survivor].status()
		context.equal(status.lifecycle, Types.Lifecycle.RUNNING, "survivor %d keeps running after the stale-answer race" % survivor)
		context.equal(status.reason, Types.Code.OK, "survivor %d reports no terminal cause" % survivor)
		for target: int in SAME_STEP_TARGETS:
			var key: String = _id(target).hex_encode()
			var barrier: Drop.Barrier = mesh.peers[survivor]._drops.barrier(key)
			context.equal(barrier != null and barrier.state == Drop.COMMITTED, true, "survivor %d commits target %d after the stale answer" % [survivor, target])
			context.equal(mesh.peers[survivor]._core.frozen_frame(target) >= 0, true, "survivor %d freezes target %d" % [survivor, target])
			context.equal(mesh.drop_events.get("%d:%d" % [survivor, target], []).size(), 1, "survivor %d emits one peer_dropped for target %d" % [survivor, target])
	context.equal(mesh.unconfirmed, 0, "the stale answer race leaves no unconfirmed reason")
	context.equal(mesh.reasons, [], "the stale answer race records no terminal reason")


func _first_same_step_packet(
	context: RefCounted,
	packets: Array[Dictionary],
	from_peer: int,
	to_peer: int,
	kind: int,
	phase: int = -1,
	stage: int = -1,
	target_slot: int = -1,
	roster_digest: int = -1,
) -> Dictionary:
	for packet: Dictionary in packets:
		if int(packet.from) != from_peer or int(packet.to) != to_peer:
			continue
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(4))
		context.equal(decoded.code, T.Code.OK, "race wire packet decodes")
		if decoded.code != T.Code.OK or decoded.message.kind != kind:
			continue
		if phase >= 0 and decoded.message.phase != phase:
			continue
		if stage >= 0 and decoded.message.stage != stage:
			continue
		if target_slot >= 0 and (decoded.message.data.is_empty() or decoded.message.data[0] != target_slot):
			continue
		if roster_digest >= 0 and decoded.message.participants_digest != roster_digest:
			continue
		return packet
	context.equal(false, true, "expected race packet from %d to %d kind %d" % [from_peer, to_peer, kind])
	return { "from": -1, "to": -1, "bytes": PackedByteArray() }


# Value: protects=lowest-slot departing targets hand coordination to a surviving proposer; fails_when=a departed slot stays coordinator and the barrier never proposes;
# why_new=the primary layout keeps survivors in the lowest slots; seam=none
func _same_step_lower_targets(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4, [], 250000, 64, 48)
	mesh["drop_events"] = { }
	mesh["reasons_by_peer"] = { }
	mesh["blocked_drops"] = { }
	mesh["barrier_wire"] = []
	mesh["blocked"] = false
	_play(context, mesh, 6, true)
	mesh.now += 1000
	var turn: int = mesh.now
	for target: int in LOWER_TARGETS:
		context.equal(mesh.peers[target].close(turn, 7), I.Code.OK, "lower-slot target says goodbye")
	var farewells: Array[Dictionary] = _drain_same_step(mesh)
	for target: int in LOWER_TARGETS:
		for survivor: int in LOWER_SURVIVORS:
			var goodbye: Dictionary = _first_same_step_packet(context, farewells, target, survivor, T.Kind.GOODBYE)
			context.equal(mesh.peers[survivor].receive(goodbye.bytes, _id(target), turn), I.Code.OK, "lower-slot survivor observes the target goodbye")
	_service_survivors(context, mesh, 700000, true, LOWER_SURVIVORS, LOWER_TARGETS)
	var expected_generation: int = int(_id(22).hex_encode().substr(0, 4).hex_to_int())
	for survivor: int in LOWER_SURVIVORS:
		var status: Types.Status = mesh.peers[survivor].status()
		context.equal(status.lifecycle, Types.Lifecycle.RUNNING, "lower-slot survivor %d keeps running" % survivor)
		context.equal(status.reason, Types.Code.OK, "lower-slot survivor %d has no terminal cause" % survivor)
		for target: int in LOWER_TARGETS:
			var key: String = _id(target).hex_encode()
			var barrier: Drop.Barrier = mesh.peers[survivor]._drops.barrier(key)
			context.equal(barrier != null and barrier.state == Drop.COMMITTED, true, "lower-slot survivor %d commits target %d" % [survivor, target])
			if barrier != null:
				context.equal(barrier.coordinator, LOWER_SURVIVORS[0], "the lowest surviving slot coordinates target %d" % target)
				context.equal(barrier.coordinator_generation, expected_generation, "the lowest surviving slot era coordinates target %d" % target)
			context.equal(mesh.peers[survivor]._core.frozen_frame(target) >= 0, true, "lower-slot survivor %d freezes target %d" % [survivor, target])
			context.equal(mesh.drop_events.get("%d:%d" % [survivor, target], []).size(), 1, "lower-slot survivor %d emits one peer_dropped for target %d" % [survivor, target])
	context.equal(mesh.unconfirmed, 0, "lower-slot targets leave no unconfirmed reason")
	context.equal(mesh.reasons, [], "lower-slot targets record no terminal reason")


# Value: protects=pre-digest COMMITTED reports cannot seed commit acknowledgement at a role rebuild; fails_when=a forged pre-digest commit_ack suppresses the retried COMMIT;
# why_new=followers accept early commit reports before a digest exists; seam=none
func _same_step_pre_digest_commit_ack(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 4, [], 250000, 64, 48)
	mesh["drop_events"] = { }
	mesh["reasons_by_peer"] = { }
	mesh["blocked_drops"] = { }
	mesh["barrier_wire"] = []
	mesh["blocked"] = false
	_play(context, mesh, 6, true)
	mesh.now += 1000
	var turn: int = mesh.now
	for target: int in LOWER_TARGETS:
		context.equal(mesh.peers[target].close(turn, 7), I.Code.OK, "pre-digest target says goodbye")
	var farewells: Array[Dictionary] = _drain_same_step(mesh)
	var g0_2: Dictionary = _first_same_step_packet(context, farewells, 0, 2, T.Kind.GOODBYE)
	var g1_2: Dictionary = _first_same_step_packet(context, farewells, 1, 2, T.Kind.GOODBYE)
	var g0_3: Dictionary = _first_same_step_packet(context, farewells, 0, 3, T.Kind.GOODBYE)
	var g1_3: Dictionary = _first_same_step_packet(context, farewells, 1, 3, T.Kind.GOODBYE)
	context.equal(mesh.peers[2].receive(g0_2.bytes, _id(0), turn), I.Code.OK, "survivor 2 observes the first lower target")
	var target0_key: String = _id(0).hex_encode()
	var target1_key: String = _id(1).hex_encode()
	var barrier: Drop.Barrier = mesh.peers[2]._drops.barrier(target0_key)
	context.equal(barrier.role, Drop.Role.FOLLOWER, "the first barrier starts as follower while the lower target owns coordination")
	var forged: T.Message = T.Message.new()
	forged.kind = T.Kind.DROP_BARRIER
	forged.session_id = _id(90, 16)
	forged.sender_id = _id(3)
	forged.connection_id = _id(23)
	forged.phase = Drop.Phase.REPORT
	forged.stage = Drop.Stage.COMMITTED
	forged.operation = barrier.operation
	forged.coordinator = barrier.coordinator
	forged.coordinator_generation = barrier.coordinator_generation
	forged.target_set_digest = barrier.target_set_digest
	forged.participants_digest = barrier.roster_digest
	forged.cut = barrier.cut
	forged.cut_digest = 0
	var era: int = barrier.generations[0]
	forged.data = PackedByteArray([0, era & 255, (era >> 8) & 255])
	var encoded: T.Result = Codec.encode(forged, _limits(4))
	context.equal(encoded.code, T.Code.OK, "the forged pre-digest report encodes")
	context.equal(mesh.peers[2].receive(encoded.bytes, _id(3), turn), I.Code.OK, "survivor 2 receives the pre-digest report")
	context.equal(barrier.commit_acks.is_empty(), true, "a pre-digest COMMITTED report is not retained")
	context.equal(mesh.peers[2].receive(g1_2.bytes, _id(1), turn), I.Code.OK, "survivor 2 observes the second lower target")
	barrier = mesh.peers[2]._drops.barrier(target0_key)
	context.equal(barrier.role, Drop.Role.PROPOSER, "the surviving coordinator slot becomes proposer")
	context.equal(barrier.commit_acks.is_empty(), true, "same-turn rebuild clears stale commit acknowledgements")
	context.equal(mesh.peers[3].receive(g0_3.bytes, _id(0), turn), I.Code.OK, "survivor 3 observes the first lower target")
	context.equal(mesh.peers[3].receive(g1_3.bytes, _id(1), turn), I.Code.OK, "survivor 3 observes the second lower target")
	var withheld_commit: bool = false
	var retried_commit: bool = false
	var waited: int = 0
	while waited < 700000:
		var terminated: bool = false
		var complete: bool = true
		for survivor: int in LOWER_SURVIVORS:
			if mesh.peers[survivor].status().lifecycle == Types.Lifecycle.TERMINATED:
				terminated = true
			for target: int in LOWER_TARGETS:
				if not mesh.peers[survivor]._drops.is_dropped(_id(target).hex_encode()):
					complete = false
		if terminated or complete:
			break
		mesh.now += 1000
		waited += 1000
		for survivor: int in LOWER_SURVIVORS:
			context.equal(mesh.peers[survivor].poll(mesh.now), I.Code.OK, "survivor services the pre-digest commit race")
		for _turn: int in range(3):
			var deliver: Array[Dictionary] = []
			for packet: Dictionary in _drain_same_step(mesh):
				if not LOWER_SURVIVORS.has(int(packet.from)) or not LOWER_SURVIVORS.has(int(packet.to)):
					continue
				var decoded: T.Result = Codec.decode(packet.bytes, _limits(4))
				if (
					decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER and decoded.message.phase == Drop.Phase.COMMIT
					and decoded.message.data.size() > 0 and decoded.message.data[0] == 0 and int(packet.from) == 2 and int(packet.to) == 3
				):
					if not withheld_commit:
						withheld_commit = true
						continue
					retried_commit = true
				deliver.append(packet)
			_deliver_same_step(context, mesh, deliver, true)
	context.equal(withheld_commit, true, "the first target 0 COMMIT was withheld")
	context.equal(retried_commit, true, "the proposer retried the COMMIT after the withheld copy")
	for survivor: int in LOWER_SURVIVORS:
		var status: Types.Status = mesh.peers[survivor].status()
		context.equal(status.lifecycle, Types.Lifecycle.RUNNING, "survivor %d keeps running after the withheld COMMIT" % survivor)
		for target: int in LOWER_TARGETS:
			var key: String = _id(target).hex_encode()
			var committed: Drop.Barrier = mesh.peers[survivor]._drops.barrier(key)
			context.equal(committed != null and committed.state == Drop.COMMITTED, true, "survivor %d commits target %d after the retry" % [survivor, target])
			context.equal(mesh.peers[survivor]._core.frozen_frame(target) >= 0, true, "survivor %d freezes target %d after the retry" % [survivor, target])
	context.equal(mesh.reasons, [], "the pre-digest commit race records no terminal reason")
