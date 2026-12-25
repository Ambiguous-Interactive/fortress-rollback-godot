extends "res://tests/unit/test_peer_drop_barrier.gd"

# Value: protects=exposed confirmation survives drop; fails_when=freeze rewrites finalized history or timeout freezes without agreement;
# why_new=equal-frontier drop tests cannot expose a lower cut; seam=none
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Basic = preload("res://tests/unit/test_peer_drop.gd")

var _hold_a_inputs: bool = false
var _drop_target_after: int = -1
var _backfill_active: bool = false
var _backfill_conflict: bool = false
var _backfill_injected: int = 0
var _backfill_certificates: int = 0


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"retained_below_confirmation",
			"certified_below_confirmation",
			"unequal_exposed_frontiers",
			"missing_actual_rows",
			"pending_repair_raised_cut",
			"pending_drop_holds_gossip_confirmation",
			"matching_frozen_backfill",
			"conflicting_frozen_backfill",
			"last_survivor_receipts",
			"released_cut_refused",
			"freeze_validation_edges",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	_backfill_active = false
	if name == "last_survivor_receipts":
		_last_survivor_receipts(context)
	elif name == "released_cut_refused":
		for certified: bool in [false, true]:
			_released_cut_refused(context, certified)
	elif name == "pending_drop_holds_gossip_confirmation":
		_pending_drop_holds_gossip_confirmation(context)
	elif name == "freeze_validation_edges":
		_freeze_validation_edges(context)
	elif name in ["matching_frozen_backfill", "conflicting_frozen_backfill"]:
		_frozen_backfill(context, name == "conflicting_frozen_backfill")
	elif name in ["unequal_exposed_frontiers", "missing_actual_rows", "pending_repair_raised_cut"]:
		_unequal_frontiers(context, name == "missing_actual_rows", name == "pending_repair_raised_cut")
	else:
		_rejected_freeze(context, name.begins_with("certified"))
	context.finish()


# Value: protects=expert drop cuts require retained actual history; fails_when=a discarded physical tag authorizes a freeze;
# why_new=below-confirmation tests reject before testing retention; seam=none
func _released_cut_refused(context: RefCounted, certified: bool) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.max_prediction_frames = 0
	config.queue_capacity = 4
	config.local_players = PackedInt32Array([0])
	config.max_snapshot_bytes = 16
	config.storage_budget_bytes = 65536
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure the external lockstep core")
	context.equal(session.set_confirmation_limit(-1).code, Types.Code.OK, "wait for the transport to confirm receipts")
	var fixture: RefCounted = Basic.new()
	for frame: int in range(3):
		fixture._advance(context, session, frame, PackedByteArray([frame + 1]))
	context.equal(session.status().confirmed_frame, -1, "the mesh has not yet confirmed the simulated rows")
	context.equal(session.retained_input_range(1), PackedInt64Array([2, 2]), "older actual rows were released before a ring wrap")
	context.equal(session.validate_player_freeze(1, 1), Types.Code.HISTORY_UNAVAILABLE, "preflight refuses a cut before recoverable simulation")
	var code: int = session.freeze_player_with_value(1, 1, PackedByteArray([2])) if certified else session.freeze_player(1, 1)
	context.equal(code, Types.Code.HISTORY_UNAVAILABLE, "a cut before recoverable simulation cannot freeze the slot")
	context.equal(session.frozen_frame(1), -1, "rejection keeps the player active")
	context.equal(session.status().pending_rollback_frame, -1, "a refused cut cannot invalidate simulated state")
	if certified:
		for frame: int in range(3, 7):
			context.equal(session.receive_input(1, frame, PackedByteArray([frame + 1])).code, Types.Code.OK, "later receipts wrap the queue")
		context.equal(session.retained_input(1, 2).is_empty(), true, "the last simulated row can also be released")
		context.equal(session.freeze_player(1, 2), Types.Code.HISTORY_UNAVAILABLE, "a released cut requires the certified value")
	var accepted: int = session.freeze_player_with_value(1, 2, PackedByteArray([3])) if certified else session.freeze_player(1, 2)
	context.equal(accepted, Types.Code.OK, "a cut at the last simulated frame still works")
	context.equal(session.submit_local_input(0, 3, PackedByteArray([7])).code, Types.Code.OK, "submit the next surviving sample")
	var result: Types.Result = session.begin_advance()
	context.equal(result.code, Types.Code.READY, "the allowed freeze continues lockstep")
	if result.batch != null:
		var request: RefCounted = result.batch.next_request()
		context.equal(request.kind, Types.Kind.ADVANCE, "the allowed freeze needs no correction")
		context.equal(request.inputs.read(1).status, Queue.Status.DISCONNECTED, "the accepted cut disconnects the slot")
		context.equal(request.inputs.read(1).bytes, PackedByteArray([3]), "the disconnected row repeats the retained cut bytes")
		context.equal(session.complete_request(request.batch_id, request.request_id, true).code, Types.Code.OK, "complete the continued step")


# Value: protects=the pending drop holds public confirmation; fails_when=new receipt gossip exposes an uncommitted row;
# why_new=the existing held-match case observes simulation advancement only; seam=none
func _pending_drop_holds_gossip_confirmation(context: RefCounted) -> void:
	_hold_a_inputs = false
	_drop_target_after = -1
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	mesh.now += 1000
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].step(mesh.now, _inputs(mesh, survivor)).code, Types.Code.OK, "simulate frame six before receipt delivery")
	var held: Array[Dictionary] = []
	for packet: Dictionary in _drain(mesh):
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
		if packet.from == 1 and packet.to == 0 and decoded.code == T.Code.OK and decoded.message.kind == T.Kind.INPUT:
			held.append(packet)
		else:
			_deliver(context, mesh, [packet])
	context.equal(held.size(), 1, "hold one original input carrier from the surviving peer")
	var proposer: Peer = mesh.peers[0]
	var exposed: int = proposer.status().confirmed_frame
	context.equal(exposed, 4, "the withheld carrier bounds confirmation to frame four")
	context.equal(proposer.status().current_frame, 7, "frame six has already simulated")
	var before: Types.FrameInputs = proposer.confirmed_inputs(exposed)
	context.equal(before != null, true, "the existing confirmed row is available before the barrier")
	context.equal(mesh.peers[2].close(mesh.now, 7), I.Code.OK, "start the barrier with a real goodbye")
	_deliver(context, mesh, _drain(mesh), true)
	var pending_seen: bool = false
	for event: Dictionary in proposer.drain_events():
		pending_seen = pending_seen or event.kind == "peer_drop_pending"
	context.equal(pending_seen, true, "the proposer publishes a pending drop before the held input arrives")
	_deliver(context, mesh, held)
	context.equal(proposer.status().confirmed_frame, exposed, "new surviving receipt gossip cannot advance pending confirmation")
	context.equal(proposer.confirmed_inputs(exposed + 1) == null, true, "the pending barrier exports no new confirmed row")
	context.equal(mesh.cuts.is_empty(), true, "the packet cannot commit a departure")
	var pending_row: Types.FrameInputs = proposer.confirmed_inputs(exposed)
	context.equal(pending_row != null, true, "the pending barrier keeps the existing row available")
	if pending_row != null and before != null:
		for player: int in range(3):
			context.equal(pending_row.read(player).bytes, before.read(player).bytes, "the pending barrier preserves each confirmed sample")
			context.equal(pending_row.read(player).status, before.read(player).status, "the pending barrier preserves each confirmed status")
	for turn: int in range(8):
		_deliver(context, mesh, _without_peer(_drain(mesh), 2))
	context.equal(mesh.cuts, { 0: 8, 1: 8 }, "the real certificate raises the cut through every retained target input")
	context.equal(proposer.status().confirmed_frame, 6, "the same receipts advance confirmation after the certificate commits")


# Value: protects=the final survivor preserves accepted target history; fails_when=the shortcut freezes below actual receipts;
# why_new=multi-survivor inventory agreement bypasses the sole-survivor shortcut; seam=none
func _last_survivor_receipts(context: RefCounted) -> void:
	for trailing_samples: int in [0, 3]:
		var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 2)
		_play(context, mesh, 6, true)
		if trailing_samples > 0:
			_leave(context, mesh, 1)
		var exposed: int = mesh.peers[0].status().confirmed_frame
		var cut: int = mesh.peers[0]._core.received_frames()[1]
		context.equal(cut, 5 + trailing_samples, "real target packets retain their full changing-input suffix")
		context.equal(cut > exposed, trailing_samples > 0, "only the extra target samples extend beyond exposed confirmation")
		_detect(context, mesh, [0])
		context.equal(mesh.peers[0]._core.frozen_frame(1), cut, "the last survivor freezes after every retained target receipt")
		context.equal(mesh.cuts.get(0, -1), cut, "the departure event names the receipt-raised cut")
		context.equal(mesh.unconfirmed, 0, "complete local history needs no missing-history fallback")
		_play(context, mesh, 12, true, [0], 1)
		var through: int = mesh.peers[0].status().confirmed_frame - 1
		context.equal(through > cut, true, "the last survivor confirms continuing play past the retained suffix")
		var expected: RefCounted = Game.new(2)
		for frame: int in range(through + 1):
			var row: Array[Dictionary] = []
			for player: int in range(2):
				var actual_frame: int = mini(frame, cut) if player == 1 else frame
				row.append({ "player": player, "bytes": _sample(player, actual_frame).hex_encode(), "status": "disconnected" if player == 1 and frame > cut else "confirmed" })
			context.equal(expected.game.advance(row).is_empty(), true, "independently apply original samples and the last actual frozen value")
			context.equal(_state_at(mesh.games[0], frame), expected.game.bytes().hex_encode(), "every continuing canonical state preserves the accepted original prefix")
			var recorded: Types.FrameInputs = mesh.peers[0].replay().inputs(frame)
			context.equal(recorded != null, true, "the corrected confirmed prefix remains replayable")
			if recorded != null:
				context.equal(recorded.read(1).bytes, _sample(1, mini(frame, cut)), "replay retains target actual bytes through the final receipt")
				context.equal(
					recorded.read(1).status,
					Queue.Status.DISCONNECTED if frame > cut else Queue.Status.CONFIRMED,
					"replay disconnect begins strictly after the last actual receipt",
				)


# Value: protects=certificates match retained cut bytes; fails_when=coordinator backfill replaces the local value before certification;
# why_new=ordinary corrupt certificates exercise only the proposer's comparison; seam=none
func _frozen_backfill(context: RefCounted, conflict: bool) -> void:
	_hold_a_inputs = false
	_drop_target_after = -1
	_backfill_active = true
	_backfill_conflict = conflict
	_backfill_injected = 0
	_backfill_certificates = 0
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	_detect(context, mesh, [0, 1], 800000, true, [], [], true)
	context.equal(_backfill_injected, 1, "inject one role-valid frozen-value backfill before the final candidate")
	context.equal(_backfill_certificates > 0, not conflict, "only a value matching the retained cut may receive a READY certificate")
	var follower: RefCounted = mesh.peers[1]._drops.barrier(_id(2).hex_encode())
	context.equal(follower.certified, not conflict, "retained actual bytes remain the follower's certification authority")
	context.equal(mesh.peers[1]._core.retained_input(2, 8), _sample(2, 8), "backfill cannot change the retained original cut input")
	context.equal(mesh.peers[1]._core.frozen_frame(2), -1 if conflict else 8, "a conflicting backfill cannot freeze the departed slot")
	if conflict:
		context.equal(mesh.reasons.has("conflicting_history"), true, "conflicting frozen backfill fails with its specific cause")
	else:
		context.equal(mesh.cuts.size(), 2, "an identical early backfill preserves normal all-survivor agreement")
		_play(context, mesh, 6, true, [0, 1], 2)
		var shared: int = mini(mesh.peers[0].status().confirmed_frame, mesh.peers[1].status().confirmed_frame) - 1
		context.equal(shared > 8, true, "the matching control continues beyond the agreed cut")
		context.equal(_state_at(mesh.games[0], shared), _state_at(mesh.games[1], shared), "the matching control preserves canonical survivor state")


# Value: protects=public freeze validation and replay tail ownership; fails_when=a refusal mutates state, BUSY freezes, or a refreeze rewrites the replay tail;
# why_new=session freeze edges had no focused assertions for invalid width, future cuts, BUSY or replay-tail preservation; seam=none
func _freeze_validation_edges(context: RefCounted) -> void:
	_freeze_validation_refusals(context)
	_freeze_certified_replay(context)


func _freeze_validation_refusals(context: RefCounted) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.local_players = PackedInt32Array([0])
	config.input_width = 2
	config.neutral_input = PackedByteArray([0, 0])
	config.max_prediction_frames = 4
	config.queue_capacity = 8
	config.max_snapshot_bytes = 8
	config.replay_max_frames = 0
	config.storage_budget_bytes = 65536
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure the freeze refusal session")
	_advance_freeze_pair(context, session, 0, PackedByteArray([1, 1]), "refusal advance")
	context.equal(session.submit_local_input(0, 1, PackedByteArray([21, 31])).code, Types.Code.OK, "stage the second local sample")
	var predicted: Types.Result = session.begin_advance()
	_complete_freeze_batch(context, session, predicted, "predicted advance")
	context.equal(session.receive_input(1, 1, PackedByteArray([9, 9])).code, Types.Code.OK, "late remote input creates a pending correction")
	context.equal(session.status().pending_rollback_frame, 1, "the refusal fixture holds a pending correction")
	context.equal(session.status().confirmed_frame, 1, "the refusal fixture exposes frame one")

	for player: int in [-1, 0, 2]:
		var player_label: String = "player %d" % player
		_expect_freeze_refused(context, session, session.validate_player_freeze(player, 1), Types.Code.INVALID_PLAYER, player_label + " validate_player_freeze")
		_expect_freeze_refused(
			context,
			session,
			session.freeze_player_with_value(player, 1, PackedByteArray([5, 5])),
			Types.Code.INVALID_PLAYER,
			player_label + " freeze_player_with_value",
		)

	var wrong_widths: Array[PackedByteArray] = [PackedByteArray(), PackedByteArray([1]), PackedByteArray([1, 2, 3])]
	for bytes: PackedByteArray in wrong_widths:
		var width_label: String = "width %d" % bytes.size()
		_expect_freeze_refused(context, session, session.freeze_player_with_value(1, 1, bytes), Types.Code.INPUT_WIDTH, width_label + " certified freeze")
	var non_typed: Variant = []
	_expect_freeze_refused(context, session, session.freeze_player_with_value(1, 1, non_typed), Types.Code.INPUT_WIDTH, "empty array payload certified freeze")

	context.equal(session.validate_player_freeze(1, 2), Types.Code.OK, "future cut preflight defers receipt history to the queue")
	_expect_freeze_refused(
		context,
		session,
		session.freeze_player_with_value(1, 2, PackedByteArray([5, 5])),
		Types.Code.HISTORY_UNAVAILABLE,
		"future unreceived cut certified freeze",
	)
	_expect_freeze_refused(context, session, session.validate_player_freeze(1, 0), Types.Code.INVALID_FRAME, "below confirmed floor preflight")
	_expect_freeze_refused(context, session, session.freeze_player_with_value(1, 0, PackedByteArray([5, 5])), Types.Code.INVALID_FRAME, "below confirmed floor certified freeze")
	for frame: int in [-1, Queue.FRAME_MAX + 1]:
		var frame_label: String = "frame %d" % frame
		_expect_freeze_refused(context, session, session.validate_player_freeze(1, frame), Types.Code.INVALID_FRAME, frame_label + " preflight")
		_expect_freeze_refused(context, session, session.freeze_player_with_value(1, frame, PackedByteArray([5, 5])), Types.Code.INVALID_FRAME, frame_label + " certified freeze")

	var opened: Types.Result = session.begin_recovery()
	context.equal(opened.code, Types.Code.READY, "open the active recovery request")
	context.equal(session.validate_player_freeze(1, 1), Types.Code.BUSY, "active request makes freeze preflight BUSY")
	context.equal(session.freeze_player_with_value(1, 1, PackedByteArray([5, 5])), Types.Code.BUSY, "active request makes certified freeze BUSY")
	context.equal(session.frozen_frame(1), -1, "BUSY certified freeze leaves the slot unfrozen")
	context.equal(session.status().pending_rollback_frame, 1, "BUSY certified freeze preserves the pending rollback")
	context.equal(session.retained_input_range(1), PackedInt64Array([0, 1]), "BUSY certified freeze preserves the retained interval")
	context.bytes_equal(session.retained_input(1, 0), PackedByteArray([1, 1]), 0, "BUSY certified freeze preserves row zero")
	context.bytes_equal(session.retained_input(1, 1), PackedByteArray([9, 9]), 1, "BUSY certified freeze preserves row one")
	_complete_freeze_batch(context, session, opened, "recovery")
	context.equal(session.status().pending_rollback_frame, -1, "completed recovery clears the pending correction")
	context.equal(session.freeze_player_with_value(1, 1, PackedByteArray([5, 5])), Types.Code.OK, "BUSY refusal leaves a later certified freeze accepted")
	context.equal(session.frozen_frame(1), 1, "later freeze records the certified cut")


func _expect_freeze_refused(context: RefCounted, session: Session, code: int, expected: int, label: String) -> void:
	context.equal(code, expected, label + " refusal code")
	context.equal(session.frozen_frame(1), -1, label + " leaves the slot unfrozen")
	context.equal(session.status().pending_rollback_frame, 1, label + " preserves the pending rollback")
	context.equal(session.retained_input_range(1), PackedInt64Array([0, 1]), label + " preserves the retained interval")
	context.bytes_equal(session.retained_input(1, 0), PackedByteArray([1, 1]), 0, label + " preserves row zero")
	context.bytes_equal(session.retained_input(1, 1), PackedByteArray([9, 9]), 1, label + " preserves row one")


func _freeze_certified_replay(context: RefCounted) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.local_players = PackedInt32Array([0])
	config.input_width = 2
	config.neutral_input = PackedByteArray([0, 0])
	config.max_prediction_frames = 4
	config.queue_capacity = 8
	config.max_snapshot_bytes = 8
	config.replay_max_frames = 8
	config.storage_budget_bytes = 1048576
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure the certified replay session")
	context.equal(session.set_confirmation_limit(-1).code, Types.Code.OK, "enable mesh confirmation for the replay session")
	for frame: int in range(4):
		_advance_freeze_pair(context, session, frame, PackedByteArray([frame + 1, frame + 1]), "replay advance %d" % frame)
		if frame == 1:
			context.equal(session.set_confirmation_limit(1).code, Types.Code.OK, "hold public confirmation at the cut")
	var certified: PackedByteArray = PackedByteArray([42, 42])
	context.equal(session.freeze_player_with_value(1, 1, certified), Types.Code.OK, "certified freeze installs the first cut value")
	context.equal(session.frozen_frame(1), 1, "certified freeze records the agreed cut")
	context.equal(session.status().pending_rollback_frame, 2, "certified freeze requires tail repair")
	context.equal(session.set_confirmation_limit(3).code, Types.Code.OK, "survivors agree the final confirmation frontier")
	context.equal(session.replay().frame_count(), 2, "unrepaired replay tail stays behind the cut")
	context.equal(session.freeze_player_with_value(1, 2, PackedByteArray([99, 99])), Types.Code.OK, "idempotent certified freeze accepts another frame and value")
	context.equal(session.frozen_frame(1), 1, "idempotent certified freeze preserves the first cut")
	context.equal(session.status().pending_rollback_frame, 2, "idempotent certified freeze preserves the pending repair")
	var opened: Types.Result = session.begin_recovery()
	_complete_freeze_batch(context, session, opened, "certified replay recovery")
	context.equal(session.status().pending_rollback_frame, -1, "recovery clears the certified freeze repair")
	context.equal(session.status().current_frame, 4, "recovery preserves the simulated prefix")
	context.equal(session.frozen_frame(1), 1, "recovery preserves the frozen cut")
	var recording: RefCounted = session.replay()
	context.equal(recording.frame_count(), 4, "recovery publishes the repaired replay tail")
	for frame: int in range(4):
		var row: Types.FrameInputs = recording.inputs(frame)
		context.equal(row != null, true, "repaired replay row exists")
		if row == null:
			continue
		var expected: PackedByteArray = PackedByteArray([frame + 1, frame + 1]) if frame <= 1 else certified
		context.bytes_equal(row.read(1).bytes, expected, frame, "replay row keeps original cut bytes and the first certified tail")
		context.equal(row.read(1).status, Queue.Status.CONFIRMED if frame <= 1 else Queue.Status.DISCONNECTED, "replay row reports the certified disconnect boundary")


func _advance_freeze_pair(context: RefCounted, session: Session, frame: int, remote: PackedByteArray, label: String) -> void:
	context.equal(session.receive_input(1, frame, remote).code, Types.Code.OK, label + " receives remote input")
	context.equal(session.submit_local_input(0, frame, PackedByteArray([20 + frame, 30 + frame])).code, Types.Code.OK, label + " submits local input")
	var opened: Types.Result = session.begin_advance()
	_complete_freeze_batch(context, session, opened, label)


func _complete_freeze_batch(context: RefCounted, session: Session, opened: Types.Result, label: String) -> void:
	context.equal(opened.code, Types.Code.READY, label + " opens the batch")
	if opened.code != Types.Code.READY:
		return
	var request: RefCounted = opened.batch.next_request()
	while request != null:
		var checksum: PackedByteArray = PackedByteArray()
		if request.kind == Types.Kind.SAVE:
			request.writer.write_bytes(PackedByteArray([request.frame]))
			checksum.resize(16)
		elif request.kind == Types.Kind.LOAD:
			var read: RefCounted = request.reader.read_bytes(1)
			context.equal(read.code, request.reader.Code.OK, label + " reads the saved snapshot")
		context.equal(session.complete_request(request.batch_id, request.request_id, true, checksum).code, Types.Code.OK, label + " completes the request")
		request = opened.batch.next_request()


func _rejected_freeze(context: RefCounted, certified: bool) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.local_players = PackedInt32Array([0])
	config.input_width = 1
	config.neutral_input = PackedByteArray([0])
	config.max_snapshot_bytes = 16
	config.storage_budget_bytes = 65536
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure remote-input core")
	var fixture: RefCounted = Basic.new()
	for frame: int in range(3):
		fixture._advance(context, session, frame, PackedByteArray([frame + 1]))
	var before: Types.FrameInputs = session.confirmed_inputs(2)
	context.equal(before != null, true, "expose a finalized confirmed row")
	context.equal(session.status().confirmed_frame, 2, "expose confirmed high-water")
	var code: int = session.freeze_player_with_value(1, 1, PackedByteArray([9])) if certified else session.freeze_player(1, 1)
	context.equal(code, Types.Code.INVALID_FRAME, "reject a cut below exposed confirmation")
	context.equal(session.frozen_frame(1), -1, "rejection cannot freeze the slot")
	context.equal(session.status().pending_rollback_frame, -1, "rejection cannot invalidate confirmed simulation")
	var after: Types.FrameInputs = session.confirmed_inputs(2)
	context.equal(after != null, true, "rejection preserves finalized export")
	if after != null:
		context.equal(after.read(1).bytes, before.read(1).bytes, "rejection preserves confirmed bytes")
		context.equal(after.read(1).status, Queue.Status.CONFIRMED, "rejection preserves confirmed status")
	context.equal(session.freeze_player(1, 2), Types.Code.OK, "a cut at the confirmed boundary still succeeds")


func _unequal_frontiers(context: RefCounted, missing: bool, pending: bool = false) -> void:
	_hold_a_inputs = false
	_drop_target_after = 7 if missing else -1
	var mesh: Dictionary = _build(context, L.Disconnect.CONTINUE, 8, 3, [], 250000, 0)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	if pending:
		mesh.now += 1000
		context.equal(mesh.peers[0].recover(mesh.now).code, Types.Code.OK, "finalize frame five before predicting the next live input")
		_drain(mesh)
		mesh.now += 1000
		context.equal(mesh.peers[0].step(mesh.now, _inputs(mesh, 0)).code, Types.Code.OK, "predict live peer frame six before its changing actual arrives")
		_drain(mesh)
	mesh.now += 1000
	mesh.peers[1].step(mesh.now, _inputs(mesh, 1))
	var one_way: Array[Dictionary] = []
	for packet: Dictionary in _drain(mesh):
		if packet.from == 1 and packet.to == 0:
			one_way.append(packet)
	_deliver(context, mesh, one_way)
	mesh.now += 1000
	if not pending:
		context.equal(mesh.peers[0].recover(mesh.now).code, Types.Code.OK, "finalize the exposed prefix before dropping")
	_drain(mesh)
	if pending:
		context.equal(mesh.peers[0].status().pending_rollback_frame, 6, "a real misprediction before the raised cut remains pending")
	var exposed: int = mesh.peers[0].status().confirmed_frame
	context.equal(exposed, 5, "the first survivor exposes frame five")
	context.equal(mesh.peers[1].status().confirmed_frame, 4, "the second survivor exposes a lower frontier")
	var before: Types.FrameInputs = mesh.peers[0]._core.confirmed_inputs(exposed)
	context.equal(before != null, true, "the higher frontier has a finalized row")
	var state_before: String = _state_at(mesh.games[0], exposed)
	_hold_a_inputs = true
	_detect(context, mesh, [0, 1], 800000, true, [], [], true)
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "complete donor history keeps every survivor running")
		context.equal(mesh.peers[survivor]._core.frozen_frame(2), 8, "the cut includes the highest target receipt")
	context.equal(mesh.cuts.is_empty(), false, "complete retained actual history permits an irreversible drop")
	context.equal(_state_at(mesh.games[0], exposed), state_before, "agreement preserves exposed canonical confirmed state")
	var after: Types.FrameInputs = mesh.peers[0]._core.confirmed_inputs(exposed)
	context.equal(after != null, true, "agreement preserves finalized export")
	if after != null:
		context.equal(after.read(2).bytes, before.read(2).bytes, "agreement preserves confirmed bytes")
		context.equal(after.read(2).status, Queue.Status.CONFIRMED, "agreement preserves confirmed status")
	if pending:
		context.equal(mesh.peers[0].status().pending_rollback_frame, 6, "commit preserves the earlier actual-input correction")
	_hold_a_inputs = false
	_play(context, mesh, 6, true, [0, 1], 2)
	var shared: int = mini(mesh.peers[0].status().confirmed_frame, mesh.peers[1].status().confirmed_frame) - 1
	context.equal(shared > 8, true, "the continuing canonical history reaches past the raised cut")
	context.equal(_state_at(mesh.games[0], shared), _state_at(mesh.games[1], shared), "survivors preserve one canonical confirmed history")
	for frame: int in range(exposed + 1, 9):
		var retained: Types.FrameInputs = mesh.peers[0]._core.confirmed_inputs(frame)
		context.equal(retained != null, true, "actual rows below raised cut remain available")
		if retained != null:
			context.equal(retained.read(2).bytes, _sample(2, frame), "raised cut preserves every target input before freezing")
			context.equal(retained.read(2).status, Queue.Status.CONFIRMED, "raised cut does not disconnect earlier receipt history")


func _state_at(game: RefCounted, frame: int) -> String:
	var result: String = ""
	for request: Dictionary in game.requests:
		if request.kind == "advance" and request.frame == frame:
			result = request.state_bytes
	return result


func _deliver(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary], terminated: bool = false) -> void:
	var accepted: Array[Dictionary] = []
	for packet: Dictionary in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
		if _backfill_active and decoded.code == T.Code.OK and decoded.message.kind == T.Kind.DROP_BARRIER:
			if decoded.message.phase == 2 and decoded.message.stage == 2:
				_backfill_certificates += 1
			if _backfill_injected == 0 and packet.from == 0 and packet.to == 1 and decoded.message.phase == 1 and decoded.message.cut_digest != 0:
				var value: PackedByteArray = _sample(2, decoded.message.cut)
				context.equal(mesh.peers[1]._core.retained_input(2, decoded.message.cut), value, "the follower independently retains the original cut value before backfill")
				if _backfill_conflict:
					value[0] ^= 1
				var backfill: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
				backfill.message.phase = 3
				backfill.message.stage = 0
				backfill.message.chunk_index = 0
				backfill.message.chunk_count = 1
				backfill.message.bytes = value
				var encoded: T.Result = Codec.encode(backfill.message, _limits(mesh.count))
				context.equal(encoded.code, T.Code.OK, "the coordinator's backfill is a valid bounded packet")
				accepted.append({ "from": 0, "to": 1, "bytes": encoded.bytes })
				decoded.message.cut_digest = mesh.peers[0]._drops._digest(value)
				encoded = Codec.encode(decoded.message, _limits(mesh.count))
				context.equal(encoded.code, T.Code.OK, "the final candidate names the injected value's actual digest")
				accepted.append({ "from": 0, "to": 1, "bytes": encoded.bytes })
				_backfill_injected += 1
				continue
		if _drop_target_after >= 0 and packet.from == 2 and packet.to == 1 and decoded.code == T.Code.OK and decoded.message.kind == T.Kind.INPUT:
			if decoded.message.start_frame + decoded.message.frame_count - 1 > _drop_target_after:
				continue
		if _hold_a_inputs and packet.from == 0 and packet.to == 1 and decoded.code == T.Code.OK and decoded.message.kind == T.Kind.INPUT:
			continue
		accepted.append(packet)
	super._deliver(context, mesh, accepted, terminated)
