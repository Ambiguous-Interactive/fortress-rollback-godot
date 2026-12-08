extends "res://tests/unit/test_peer_drop_backfill.gd"

var _inventory_emissions: Array[Dictionary] = []
var _inventory_receipts: Array[Dictionary] = []
var _lost_inventory: Array[Dictionary] = []
var _drop_first_inventory: bool = false
var _prepare_emissions: Array[Dictionary] = []
var _prepare_receipts: Array[Dictionary] = []
var _history_receipts: Array[Dictionary] = []
var _history_emissions: Array[Dictionary] = []
var _history_routing: Array[Dictionary] = []
var _lost_history: Array[Dictionary] = []
var _commit_emissions: Array[Dictionary] = []
var _commit_receipts: Array[Dictionary] = []
const Observation = preload("res://tests/oracle/drop_history_observer.gd")
var _observation: Observation = Observation.new()
var _ack_emissions: Array[Dictionary] = []
var _ack_receipts: Array[Dictionary] = []
var _lost_ack: Array[Dictionary] = []
var _drop_first_ack: bool = false
var _lost_commit: Array[Dictionary] = []
var _drop_first_commit: bool = false
var _drop_first_history: bool = false
var _drop_all_history: bool = false
var _corrupt_interior_history: bool = false
var _drop_first_prepare: bool = false
var _unrouted_prepare: bool = false
var _lost_prepare: Array[Dictionary] = []
var _unrouted: Array[Dictionary] = []
var _warmup_frames: int = 0

const Base = preload("res://tests/unit/test_peer_drop_backfill.gd")

const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd") # gdlint-ignore duplicated-load


class ObservedGame:
	extends Base.WideGame
	const InputQueue = preload("res://addons/fortress_rollback/core/input_queue.gd") # gdlint-ignore duplicated-load
	var applied: Dictionary = { }


	static func status_name(status: int) -> String:
		match status:
			InputQueue.Status.NONE:
				return "none"
			InputQueue.Status.CONFIRMED:
				return "confirmed"
			InputQueue.Status.PREDICTED:
				return "predicted"
			InputQueue.Status.DISCONNECTED:
				return "disconnected"
		return "unknown:" + str(status)


	func simulate_frame(at: int, inputs: S.FrameInputs) -> bool:
		var row: Array[Dictionary] = []
		for player: int in range(values.size()):
			var input: S.InputResult = inputs.read(player)
			if input.code != S.Code.OK:
				return false
			row.append({ "bytes": input.bytes.hex_encode(), "status": status_name(input.status) })
		if not super.simulate_frame(at, inputs):
			return false
		applied[at] = row
		return true


func observe(
	context: RefCounted,
	status_control: int = -1,
	drop_first_history: bool = false,
	missing_rows: int = 1,
	corrupt_interior: bool = false,
	target_slots: int = 1,
	unequal: bool = false,
	drop_first_commit: bool = false,
	drop_first_ack: bool = false,
	drop_first_inventory: bool = false,
	drop_first_prepare: bool = false,
	unrouted_prepare: bool = false,
	warmup: int = 0,
	donor_timeout_case: String = "",
) -> Dictionary:
	_warmup_frames = warmup
	_drop_first_inventory = drop_first_inventory
	_drop_first_prepare = drop_first_prepare
	_unrouted_prepare = unrouted_prepare
	_drop_first_ack = drop_first_ack
	_drop_first_commit = drop_first_commit
	_drop_first_history = drop_first_history
	_drop_all_history = donor_timeout_case == "timeout"
	_observation.track_history = not donor_timeout_case.is_empty()
	_corrupt_interior_history = corrupt_interior
	_mode = "remote_donor"
	_missing_peer = 0
	_width = 4
	_window = 8
	_slots = target_slots
	_seen = 0
	_donor_sources.clear()
	var mesh: Dictionary = _wide_mesh(context)
	for peer: int in range(3):
		_observation.install(mesh.peers[peer], peer)
		var game: ObservedGame = ObservedGame.new(3 * _slots)
		context.equal(mesh.peers[peer]._driver.configure(mesh.peers[peer]._core, game), Types.Code.OK, "install actual request observer")
		mesh.games[peer] = game
	_play(context, mesh, 6 + warmup, true)
	_leave(context, mesh, 2)
	if missing_rows == 4:
		_leave(context, mesh, 2)
	if unequal:
		_play(context, mesh, 1, true, [0])
	var before: Array[Dictionary] = []
	for peer: int in range(2):
		var targets: Array[Dictionary] = []
		for slot: int in range(2 * _slots, 3 * _slots):
			var interval: PackedInt64Array = mesh.peers[peer]._core.retained_input_range(slot)
			targets.append({ "slot": slot, "first": interval[0], "last": interval[1] })
		before.append({ "confirmed": mesh.peers[peer].status().confirmed_frame, "targets": targets })
	var expired_original_rows: Array[bool] = []
	if warmup > 0:
		for peer: int in range(2):
			expired_original_rows.append(mesh.peers[peer]._core._queues[2 * _slots].confirmed_input(0).code == Queue.Code.NO_CONFIRMED_INPUT)
	var opening: Array[Dictionary] = []
	if not donor_timeout_case.is_empty():
		opening = _donor_opening(context, mesh)
		if _drop_all_history:
			return _donor_timeout(context, mesh, before, opening)
	_detect(context, mesh, [0, 1], 800000, true, [], [], true)
	var cuts: Array = []
	for peer: int in range(2):
		var target_cuts: Array[int] = []
		for slot: int in range(2 * _slots, 3 * _slots):
			target_cuts.append(mesh.peers[peer]._core.frozen_frame(slot))
		cuts.append(target_cuts)
	_play(context, mesh, 16, true, [0, 1], 2)
	var survivors: Array[Dictionary] = []
	for peer: int in range(2):
		var rows: Array[Dictionary] = []
		for frame: int in range(warmup, warmup + 20):
			var row: Types.FrameInputs = mesh.peers[peer]._core.confirmed_inputs(frame)
			var inputs: Array[String] = []
			if status_control >= 0 and peer == 0 and frame == 0:
				row._statuses[0] = status_control
			for player: int in range(3 * _slots):
				var input: Types.InputResult = row.read(player)
				context.equal(input.code, Types.Code.OK, "export actual finalized original input")
				if input.code != Types.Code.OK:
					break
				inputs.append(input.bytes.hex_encode())
				var expected: int = Queue.Status.DISCONNECTED if player >= 2 * _slots and frame > 7 + missing_rows + warmup else Queue.Status.CONFIRMED
				context.equal(ObservedGame.status_name(input.status), ObservedGame.status_name(expected), "observed finalized export status")
			rows.append(
				{ "frame": frame, "inputs": inputs, "state": { "frame": frame, "bytes": mesh.games[peer].states[frame].hex_encode(), "inputs": mesh.games[peer].applied[frame] } }
			)
		survivors.append({ "peer": peer, "current_frame": mesh.peers[peer].status().current_frame, "confirmed_frame": mesh.peers[peer].status().confirmed_frame, "rows": rows })
	context.equal(_observation.publications.is_empty(), true, "every accepted observed control reaches owned routing")
	var result: Dictionary = {
		"format": 6,
		"complete": true,
		"missing_rows": missing_rows,
		"target_slots": _slots,
		"before": before,
		"cuts": cuts,
		"history_packets": _seen,
		"donors": _donor_sources.keys(),
		"inventory_emissions": _inventory_emissions,
		"inventory_receipts": _inventory_receipts,
		"prepare_emissions": _prepare_emissions,
		"prepare_receipts": _prepare_receipts,
		"lost_inventory": _lost_inventory,
		"lost_prepare": _lost_prepare,
		"lost_history": _lost_history,
		"lost_commit": _lost_commit,
		"lost_ack": _lost_ack,
		"ack_emissions": _ack_emissions,
		"ack_receipts": _ack_receipts,
		"commit_emissions": _commit_emissions,
		"commit_receipts": _commit_receipts,
		"history_emissions": _history_emissions,
		"history_receipts": _history_receipts,
		"survivors": survivors,
		"failures": context.failures,
	}

	if not opening.is_empty():
		result.opening = opening
		result.history_publications = _observation.history_publications
		result.history_routing = _history_routing
	if warmup > 0:
		result.warmup = warmup
		result.expired_original_rows = expired_original_rows
	return result


func _exposed_rows(context: RefCounted, peer: Peer, game: ObservedGame, frontier: int) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for frame: int in range(frontier + 1):
		var row: Types.FrameInputs = peer.confirmed_inputs(frame)
		context.equal(row != null, true, "public confirmed row remains accessible")
		if row == null:
			continue
		var inputs: Array[Dictionary] = []
		for slot: int in range(3 * _slots):
			var input: Types.InputResult = row.read(slot)
			context.equal(input.code, Types.Code.OK, "public confirmed slot remains accessible")
			inputs.append({ "bytes": input.bytes.hex_encode(), "status": ObservedGame.status_name(input.status) })
		rows.append({ "frame": frame, "inputs": inputs, "state": { "frame": frame, "bytes": game.states[frame].hex_encode(), "inputs": game.applied[frame] } })
	return rows


func _donor_opening(context: RefCounted, mesh: Dictionary) -> Array[Dictionary]:
	var survivors: Array[Dictionary] = []
	for index: int in range(2):
		var result: Driver.StepResult = mesh.peers[index].recover(mesh.now)
		context.equal(result.code, Types.Code.OK, "apply pending corrections before exposing original rows")
	_deliver(context, mesh, _without_peer(_drain(mesh), 2))
	for index: int in range(2):
		var peer: Peer = mesh.peers[index]
		var status: Types.Status = peer.status()
		survivors.append(
			{
				"peer": index,
				"rows_before": _exposed_rows(context, peer, mesh.games[index], status.confirmed_frame),
				"confirmed_before": status.confirmed_frame,
				"frame_before": status.current_frame,
				"game_before": mesh.games[index].bytes().hex_encode(),
			}
		)
	return survivors


func _donor_timeout(context: RefCounted, mesh: Dictionary, before: Array[Dictionary], survivors: Array[Dictionary]) -> Dictionary:
	mesh.drop_failures = []
	mesh.terminal_ticks = { }
	_detect(context, mesh, [0, 1], 800000, true, [], [], true)
	for index: int in range(2):
		var peer: Peer = mesh.peers[index]
		var result: Dictionary = survivors[index]
		var advanced: Driver.StepResult = peer.step(mesh.now, _inputs(mesh, index))
		var status: Types.Status = peer.status()
		result.rows_after = _exposed_rows(context, peer, mesh.games[index], result.confirmed_before)
		result.confirmed_after = status.confirmed_frame
		result.frame_after = status.current_frame
		result.game_after = mesh.games[index].bytes().hex_encode()
		result.advance = advanced.code
		result.lifecycle = status.lifecycle
		result.target_receipts = Array(peer._core.received_frames()).slice(2 * _slots)
		result.started_us = peer._drops.barrier(_id(2).hex_encode()).started_us
		result.terminal = mesh.terminal_ticks.get(index, { })
		var cuts: Array[int] = []
		for slot: int in range(2 * _slots, 3 * _slots):
			cuts.append(peer._core.frozen_frame(slot))
		result.cuts = cuts
	context.equal(_observation.publications.is_empty(), true, "every accepted observed control reaches owned routing")
	return {
		"before": before,
		"survivors": survivors,
		"terminal_events": mesh.drop_failures,
		"drop_events": mesh.cuts,
		"prepare_emissions": _prepare_emissions,
		"prepare_receipts": _prepare_receipts,
		"inventory_emissions": _inventory_emissions,
		"inventory_receipts": _inventory_receipts,
		"history_publications": _observation.history_publications,
		"history_routing": _history_routing,
		"history_emissions": _history_emissions,
		"history_receipts": _history_receipts,
		"lost_history": _lost_history,
		"commit_emissions": _commit_emissions,
		"commit_receipts": _commit_receipts,
		"ack_emissions": _ack_emissions,
		"ack_receipts": _ack_receipts,
		"failures": context.failures,
	}


func _drain(mesh: Dictionary) -> Array[Dictionary]:
	if mesh.has("terminal_ticks"):
		for index: int in range(2):
			_observe_terminal(mesh, index)
	return super._drain(mesh)


func _observe_terminal(mesh: Dictionary, index: int, receive: Variant = null) -> void:
	if not mesh.terminal_ticks.has(index) and mesh.peers[index].status().lifecycle == Types.Lifecycle.TERMINATED:
		mesh.terminal_ticks[index] = { "at_us": mesh.now, "receive": receive }


func _deliver(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary], terminated: bool = false) -> void:
	for packet: Dictionary in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
		if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.INPUT and packet.from == 2 and packet.to == 0:
			if decoded.message.start_frame + decoded.message.frame_count - 1 > 7 + _warmup_frames:
				continue
		if (
			_unrouted_prepare and _unrouted.is_empty() and decoded.code == T.Code.OK \
					and decoded.message.kind == T.Kind.DROP_BARRIER
			and decoded.message.phase == Drop.Phase.PREPARE
		) \
				and decoded.message.stage == Drop.Stage.HISTORY:
			# The donor plan is the prepare that bypassed the observer before this
			# seam: dropping it before routing leaves its recorded publication
			# unmatched, so the completeness assertion, not the Python comparator,
			# is what fails.
			_unrouted.append({ "from": packet.from, "to": packet.to, "packet": packet.bytes.hex_encode() })
			continue
		var inventory_emission: Dictionary = { }
		var history_emission: Dictionary = { }
		var commit_emission: Dictionary = { }
		var ack_emission: Dictionary = { }
		var prepare_emission: Dictionary = { }
		if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
			var publication_order: int = -1
			var history: bool = decoded.message.phase == Drop.Phase.BACKFILL and decoded.message.stage == Drop.Stage.HISTORY
			if Observation.tracked(decoded.message.phase, decoded.message.stage) or (_observation.track_history and history):
				publication_order = _observation.take(packet.from, packet.to, packet.bytes)
				context.equal(publication_order > 0, true, "match actual accepted barrier publication before routing")
			# The pinned trace observes survivor-to-survivor controls only, so the
			# coordinator's proposal is captured on the same survivor link.
			if decoded.message.phase == Drop.Phase.PREPARE and packet.from == 0 and packet.to == 1:
				prepare_emission = { "from": packet.from, "to": packet.to, "packet": packet.bytes.hex_encode(), "emission": _prepare_emissions.size(), "order": publication_order }
				_prepare_emissions.append(prepare_emission)
			if decoded.message.phase == Drop.Phase.REPORT and decoded.message.stage == Drop.Stage.INVENTORY:
				inventory_emission = {
					"from": packet.from,
					"to": packet.to,
					"packet": packet.bytes.hex_encode(),
					"emission": _inventory_emissions.size(),
					"order": publication_order,
				}
				_inventory_emissions.append(inventory_emission)
			if decoded.message.phase == Drop.Phase.REPORT and decoded.message.stage == Drop.Stage.COMMITTED:
				ack_emission = { "from": packet.from, "to": packet.to, "packet": packet.bytes.hex_encode(), "emission": _ack_emissions.size(), "order": publication_order }
				_ack_emissions.append(ack_emission)
			if decoded.message.phase == Drop.Phase.COMMIT:
				commit_emission = { "from": packet.from, "to": packet.to, "packet": packet.bytes.hex_encode(), "emission": _commit_emissions.size(), "order": publication_order }
				_commit_emissions.append(commit_emission)
			if history:
				history_emission = {
					"from": packet.from,
					"to": packet.to,
					"bytes": decoded.message.bytes.hex_encode(),
					"packet": packet.bytes.hex_encode(),
					"emission": _history_emissions.size(),
				}
				_history_emissions.append(history_emission)
				if _observation.track_history:
					_history_routing.append({ "emission": history_emission.emission, "order": publication_order, "at_us": mesh.now })
		if _drop_first_prepare and _lost_prepare.is_empty() and not prepare_emission.is_empty():
			_lost_prepare.append(prepare_emission)
			continue
		if _drop_first_inventory and _lost_inventory.is_empty() and not inventory_emission.is_empty():
			_lost_inventory.append(inventory_emission)
			continue
		if _drop_first_ack and _lost_ack.is_empty() and not ack_emission.is_empty():
			_lost_ack.append(ack_emission)
			continue
		if _drop_first_commit and _lost_commit.is_empty() and not commit_emission.is_empty():
			_lost_commit.append(commit_emission)
			continue
		if (_drop_all_history or (_drop_first_history and _lost_history.is_empty())) and not history_emission.is_empty():
			_lost_history.append(history_emission)
			continue
		if _corrupt_interior_history and not history_emission.is_empty() and packet.to == 0:
			decoded.message.bytes = decoded.message.bytes.duplicate()
			var original: int = decoded.message.bytes[4 * _slots]
			decoded.message.bytes[4 * _slots] = decoded.message.bytes[8 * _slots]
			decoded.message.bytes[8 * _slots] = original
			var altered: T.Result = Codec.encode(decoded.message, _limits(mesh.count))
			context.equal(altered.code, T.Code.OK, "interior corruption preserves valid packet dimensions")
			packet = packet.duplicate(true)
			packet.bytes = altered.bytes
			history_emission = history_emission.duplicate(true)
			history_emission.bytes = decoded.message.bytes.hex_encode()
			history_emission.packet = packet.bytes.hex_encode()
		var receipt_order: int = -1
		if not inventory_emission.is_empty() or not commit_emission.is_empty() or not ack_emission.is_empty() \
				or (_observation.track_history and not prepare_emission.is_empty()):
			receipt_order = _next_order(context)
		var code: int = mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now)
		if mesh.has("terminal_ticks"):
			var receive: Dictionary = { "from": packet.from }
			if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
				receive.merge({ "phase": decoded.message.phase, "reason": decoded.message.reason })
			_observe_terminal(mesh, packet.to, receive)
		if terminated and code == I.Code.TERMINATED:
			continue
		context.equal(code, I.Code.OK, "deliver actual encoded packet")
		if code == I.Code.OK and not inventory_emission.is_empty():
			_inventory_receipts.append(_received(inventory_emission, receipt_order))
		if code == I.Code.OK and not ack_emission.is_empty():
			_ack_receipts.append(_received(ack_emission, receipt_order))
		if code == I.Code.OK and not commit_emission.is_empty():
			_commit_receipts.append(_received(commit_emission, receipt_order))
		if code == I.Code.OK and not prepare_emission.is_empty():
			_prepare_receipts.append(_received(prepare_emission, receipt_order if _observation.track_history else _next_order(context)))
		if code == I.Code.OK and decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
			if decoded.message.phase == Drop.Phase.BACKFILL and decoded.message.stage == Drop.Stage.HISTORY:
				_seen += 1
				_donor_sources[packet.from] = true
				_history_receipts.append(history_emission)


func _received(emission: Dictionary, order: int) -> Dictionary:
	var result: Dictionary = emission.duplicate(true)
	result.order = order
	return result


## Every counter draw the fixture records is guarded: exhaustion is a fixture
## failure, never a confusing Python-side order diagnostic.
func _next_order(context: RefCounted) -> int:
	var order: int = _observation.next_order()
	context.equal(order > 0, true, "observation counter available")
	return order
