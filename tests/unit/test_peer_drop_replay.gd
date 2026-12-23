extends "res://tests/unit/test_peer_drop_backfill.gd"

# Value: protects=decoded drop recordings preserve repaired original history and statuses, including a five-peer lossy graceful drop;
# fails_when=donor recovery records speculative or status-free rows or rewrites below the certified cut;
# why_new=barrier tests compare live state but never decode and replay its recording; seam=none
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const Player = preload("res://addons/fortress_rollback/core/replay_player.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const FiveDrop = preload("res://addons/fortress_rollback/core/peer_drop_barrier.gd")
const FRAMES: int = 12
const CUT: int = 8
const STATUS_BONUS: int = 100003
const FIVE_SEED: int = 91001018
const FIVE_PLAYERS: int = 5
const FIVE_WIDTH: int = 1028
const FIVE_FRAMES: int = 20
const FIVE_BEFORE_DROP: int = 12
const FIVE_TARGET: int = 4
const FIVE_BY: int = 3
const FIVE_LOSS: int = 7
const FIVE_REORDER: int = 19
const FIVE_DETECT_US: int = 600000
const FIVE_SETTLE_ROUNDS: int = 24

var _five_samples: Dictionary = { }
var _five_prefix: Dictionary = { }


class RecordingGame:
	extends WideGame

	func save_state(at: int, writer: RefCounted) -> Driver.SaveResult:
		var hash: HashingContext = HashingContext.new()
		hash.start(HashingContext.HASH_MD5)
		hash.update(bytes())
		return Driver.SaveResult.new(at == frame and writer.write_bytes(bytes()) == 0, hash.finish())


	func simulate_frame(at: int, inputs: Types.FrameInputs) -> bool:
		if not super.simulate_frame(at, inputs):
			return false
		for slot: int in values.size():
			if inputs.read(slot).status == Queue.Status.DISCONNECTED:
				values[slot] += STATUS_BONUS * (slot + 1)
		states[at] = bytes()
		return true


func cases() -> PackedStringArray:
	return PackedStringArray(["remote_donor_recording", "lost_reordered_history_recording", "five_player_lossy_graceful_drop"])


func run_case(name: String, context: RefCounted) -> void:
	if name == "five_player_lossy_graceful_drop":
		_five_lossy_graceful_drop(context)
		context.finish()
		return
	_mode = "remote_donor" if name == "remote_donor_recording" else "loss_reorder"
	_slots = 1 if _mode == "remote_donor" else 2
	_missing_peer = 0 if _mode == "remote_donor" else 1
	_seen = 0
	_dropped_chunk = false
	_reordered = false
	_held.clear()
	_donor_sources.clear()
	var mesh: Dictionary = _recording_mesh(
		context,
		FRAMES,
		func(players: int) -> RefCounted:
			return RecordingGame.new(players),
	)
	_play(context, mesh, 6, true)
	_leave(context, mesh, 2)
	for slot: int in range(2 * _slots, 3 * _slots):
		context.equal(mesh.peers[_missing_peer]._core.received_frames()[slot], CUT - 1, "real recipient lacks the final original target row")
		context.equal(mesh.peers[1 - _missing_peer]._core.received_frames()[slot], CUT, "real donor retains the original missing row")
	_detect(context, mesh, [0, 1], 800000, true, [], [], true)
	context.equal(_seen > 0, true, "actual encoded historical chunks were delivered")
	context.equal(_donor_sources.keys(), [1 - _missing_peer], "only the selected survivor supplies original history")
	context.equal(mesh.cuts, { 0: CUT, 1: CUT }, "all survivors commit the receipt-raised cut")
	if _mode == "remote_donor":
		context.equal(mesh.peers[0]._drops.barrier(_id(2).hex_encode()).history.donor, 1, "the donor differs from the coordinator")
	else:
		context.equal(_dropped_chunk, true, "first history chunk was lost")
		context.equal(_reordered, true, "retry was delivered after its successor")
	_play(context, mesh, 6, true, [0, 1], 2)
	for _round: int in 4:
		for survivor: int in [0, 1]:
			context.equal(mesh.peers[survivor].recover(mesh.now).code, Types.Code.OK, "finalize late receipts without another input sample")
		_deliver(context, mesh, _without_peer(_drain(mesh), 2))
	for survivor: int in [0, 1]:
		var peer: Peer = mesh.peers[survivor]
		context.equal(peer.status().current_frame, FRAMES, "recovery preserves the exact final boundary")
		context.equal(mesh.games[survivor].bytes(), _original_state(FRAMES), "live state includes original inputs and disconnect effects")
		context.equal(peer._core.statistics().resimulated_frames > 0, true, "each survivor actually corrects predicted history")
		context.equal(peer.capture_replay_boundary().code, Types.Code.OK, "capture the finalized drop recording without advancement")
		context.equal(peer.status().current_frame, FRAMES, "capture adds no forward frame")
		var decoded: Replay = Replay.new()
		context.equal(decoded.decode(peer.replay().to_bytes()), Replay.DecodeCode.OK, "decode actual survivor recording")
		context.equal(decoded.frame_count(), FRAMES, "all original and continued rows are finalized")
		context.equal(decoded.skipped_frames(), 0, "donor repair does not substitute neutral rows")
		for frame: int in FRAMES:
			for slot: int in 3 * _slots:
				var input: Types.InputResult = decoded.inputs(frame).read(slot)
				var disconnected: bool = slot >= 2 * _slots and frame > CUT
				context.equal(input.bytes, _sample(slot, CUT if disconnected else frame), "decoded recording preserves every original and frozen sample")
				context.equal(input.status, Queue.Status.DISCONNECTED if disconnected else Queue.Status.CONFIRMED, "decoded status changes strictly after the certified cut")
		for expert: bool in [false, true]:
			for fault: String in ["none", "last_input", "disconnect_status", "terminal"]:
				_play_recording(context, decoded, expert, fault)
	context.finish()


func _original_state(boundary: int) -> PackedByteArray:
	var state: PackedByteArray = PackedByteArray()
	state.resize(8 * (3 * _slots + 1))
	state.encode_s64(0, boundary)
	for slot: int in 3 * _slots:
		var value: int = 0
		for frame: int in boundary:
			var disconnected: bool = slot >= 2 * _slots and frame > CUT
			for byte: int in _sample(slot, CUT if disconnected else frame):
				value += byte
			if disconnected:
				value += STATUS_BONUS * (slot + 1)
		state.encode_s64(8 * (slot + 1), value)
	return state


func _play_recording(context: RefCounted, source: Replay, expert: bool, fault: String) -> void:
	var changed: Replay = source.owned_copy()
	if fault == "last_input":
		changed._inputs[(FRAMES - 1) * changed.player_count() * _width] ^= 1
	elif fault == "disconnect_status":
		var frame: int = CUT + 1
		changed._statuses[frame * changed.player_count() + 2 * _slots] = Queue.Status.CONFIRMED
		# Keep a valid input digest to exercise the status-sensitive state comparison itself.
		var digest: PackedByteArray = changed.computed_input_digest(frame)
		for index: int in Replay.DIGEST_BYTES:
			changed._digests[frame * Replay.DIGEST_BYTES + index] = digest[index]
	elif fault == "terminal":
		changed._terminal_checksum[0] ^= 1
	var decoded: Replay = Replay.new()
	context.equal(decoded.decode(changed.to_bytes()), Replay.DecodeCode.OK, "serialized control reaches the installed decoder")
	var player: Player = Player.new()
	var game: RecordingGame = RecordingGame.new(decoded.player_count())
	var bound: int = 8 * (decoded.player_count() + 1)
	var configured: int = player.configure_expert(decoded, bound) if expert else player.configure(decoded, game, bound)
	context.equal(configured, Types.Code.OK, "configure decoded callback/expert playback")
	var stop: int = { "none": FRAMES + 1, "last_input": FRAMES - 1, "disconnect_status": CUT + 2, "terminal": FRAMES }[fault]
	for boundary: int in stop:
		context.equal(_dispatch(player, game) if expert else player.step(), Types.Code.OK, "play finalized rows and matching state checksums")
		if fault != "disconnect_status" or boundary < CUT + 1:
			context.equal(game.bytes(), _original_state(mini(boundary + 1, FRAMES)), "every replayed boundary matches independently reconstructed originals")
	if fault == "none":
		context.equal(player.is_final_state_validated(), true, "decoded survivor recording validates the captured terminal state")
		context.equal(player.is_complete(), true, "decoded survivor playback completes")
		context.equal(player.checked_checksum_count(), FRAMES + 1, "every recorded input boundary and terminal checksum actually matched")
		context.equal(_dispatch(player, game) if expert else player.step(), Types.Code.FRAME_EXHAUSTED, "terminal verification consumes no extra input")
	else:
		context.equal(_dispatch(player, game) if expert else player.step(), Types.Code.DESYNC, "serialized corruption fails at its owning comparison")
		context.equal(player.failure_frame(), stop, "failure names the first bad input or state boundary")
		var comparison: String = "input_digest" if fault == "last_input" else "state_checksum"
		context.equal(player.failure_comparison(), comparison, "status corruption is caught independently of its input digest")
		context.equal(player.is_complete(), false, "corrupted recordings cannot complete")
	context.state(player.current_frame(), game.bytes())


func _dispatch(player: Player, game: RecordingGame) -> int:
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


func _five_lossy_graceful_drop(context: RefCounted) -> void:
	_five_samples.clear()
	_five_prefix.clear()
	_mode = "five_lossy"
	_slots = 1
	_missing_peer = -1
	_width = FIVE_WIDTH
	_window = 8
	_seen = 0
	_dropped_chunk = false
	_reordered = false
	_held.clear()
	_donor_sources.clear()
	var mesh: Dictionary = _recording_mesh(
		context,
		FIVE_FRAMES,
		func(players: int) -> RefCounted:
			return RecordingGame.new(players),
		0,
		FIVE_PLAYERS,
	)
	mesh["seq"] = 0
	mesh["dropped"] = 0
	mesh["reordered"] = 0
	mesh["backfill"] = 0
	mesh["dropped_kinds"] = { }
	mesh["reordered_kinds"] = { }
	mesh["target_drop_done"] = false
	var survivors: Array[int] = [0, 1, 2, 3]
	var everyone: Array[int] = [0, 1, 2, 3, 4]
	_five_play(context, mesh, FIVE_BEFORE_DROP, everyone)
	var target_receipts: Array[int] = []
	for survivor: int in survivors:
		target_receipts.append(int(mesh.peers[survivor]._core.received_frames()[FIVE_TARGET]))
	var highest_target: int = target_receipts[0]
	var lowest_target: int = target_receipts[0]
	for receipt: int in target_receipts:
		highest_target = maxi(highest_target, receipt)
		lowest_target = mini(lowest_target, receipt)
	context.equal(highest_target, FIVE_BEFORE_DROP - 1, "a donor retained the target's final original input")
	context.equal(lowest_target < highest_target, true, "loss withheld the target's final input from at least one survivor")
	var snapshots: Dictionary = _five_snapshot_exposed(context, mesh, survivors)
	context.equal(mesh.peers[FIVE_TARGET].close(mesh.now, 7), I.Code.OK, "target peer departs gracefully with a goodbye")
	_five_deliver(context, mesh, _drain(mesh), survivors)
	_five_detect(context, mesh, survivors, FIVE_DETECT_US)
	var cuts: Dictionary = mesh.cuts
	context.equal(cuts.size(), survivors.size(), "every survivor commits the graceful departure")
	var cut: int = int(cuts.get(0, -1))
	context.equal(cut, FIVE_BEFORE_DROP - 1, "the graceful departure freezes at the last actual target receipt")
	for survivor: int in survivors:
		var peer: Peer = mesh.peers[survivor]
		context.equal(mesh.cuts.get(survivor, -1), cut, "all survivors repeat the same certified cut")
		var barrier: Variant = peer._drops.barrier(_id(FIVE_TARGET).hex_encode())
		context.equal(barrier != null and barrier.state == FiveDrop.COMMITTED, true, "each survivor commits the explicit barrier")
		if barrier != null:
			context.equal(barrier.automatic, false, "the goodbye uses the explicit departure path")
			context.equal(int(barrier.cut), cut, "the certified barrier names the repeated cut")
		context.equal(peer._core.frozen_frame(FIVE_TARGET), cut, "each survivor freezes the departed slot at the cut")
		context.equal(peer._core.retained_input(FIVE_TARGET, cut), _five_sample(FIVE_TARGET, cut), "each survivor retains the original cut input")
		context.equal(peer.status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the graceful departure")
		context.equal(peer.status().reason, Types.Code.OK, "no terminal cause after the graceful departure")
		context.equal(cut >= int(snapshots[survivor].exposed), true, "the certified cut preserves every exposed confirmed frame")
	var dropped_kinds: Dictionary = mesh.dropped_kinds
	var reordered_kinds: Dictionary = mesh.reordered_kinds
	context.equal(int(mesh.dropped) > 0, true, "deterministic loss dropped actual encoded packets")
	context.equal(int(mesh.reordered) > 0, true, "deterministic reordering delivered a packet after its successor")
	context.equal(int(dropped_kinds.get(T.Kind.INPUT, 0)) > 0, true, "loss dropped original input packets")
	context.equal(int(dropped_kinds.get(T.Kind.DROP_BARRIER, 0)) > 0, true, "loss dropped coordinated barrier packets")
	context.equal(int(reordered_kinds.get(T.Kind.INPUT, 0)) > 0, true, "reordering held input packets past successors")
	context.equal(int(reordered_kinds.get(T.Kind.DROP_BARRIER, 0)) > 0, true, "reordering held barrier packets past successors")
	context.equal(mesh.target_drop_done, true, "the deterministic loss schedule withheld the final target input from the initiator")
	context.equal(int(mesh.backfill) > 0, true, "lossy drop barrier delivered donor backfill history to a survivor")
	context.equal(mesh.reasons.is_empty(), true, "no survivor falls back to an unconfirmed drop")
	_five_play(context, mesh, FIVE_FRAMES - FIVE_BEFORE_DROP, survivors)
	_five_settle(context, mesh, survivors)
	var first_decoded: Replay = null
	for survivor: int in survivors:
		var peer: Peer = mesh.peers[survivor]
		context.equal(peer.status().current_frame, FIVE_FRAMES, "the survivor reaches the exact final boundary")
		context.equal(peer.recording_status().finalized_frames, FIVE_FRAMES, "every original and continued row is finalized")
		context.equal(mesh.games[survivor].bytes(), _five_original_state(FIVE_FRAMES, cut), "live state preserves original history and the frozen suffix")
		var before: int = peer.status().current_frame
		context.equal(peer.capture_replay_boundary().code, Types.Code.OK, "capture the finalized five-player recording without advancement")
		context.equal(peer.status().current_frame, before, "capture adds no forward frame")
		var encoded: PackedByteArray = peer.replay().to_bytes()
		context.equal(encoded.size() > 0, true, "the survivor recording serializes")
		var decoded: Replay = Replay.new()
		context.equal(decoded.decode(encoded), Replay.DecodeCode.OK, "decode the actual five-player survivor recording")
		context.equal(decoded.to_bytes(), encoded, "the decoded five-player recording round-trips byte-identically")
		var roundtrip: Replay = Replay.new()
		context.equal(roundtrip.decode(decoded.to_bytes()), Replay.DecodeCode.OK, "decode the round-tripped survivor recording")
		context.equal(decoded.player_count(), FIVE_PLAYERS, "the recording keeps all five player slots")
		context.equal(decoded.frame_count(), FIVE_FRAMES, "the recording keeps the exact final boundary")
		context.equal(decoded.skipped_frames(), 0, "donor repair never substitutes neutral rows")
		context.equal(decoded.checksum(FIVE_FRAMES).size(), Replay.CHECKSUM_BYTES, "capture records the terminal boundary checksum")
		_five_verify_recording(context, decoded, cut, snapshots[survivor], survivor)
		_five_play_decoded(context, decoded, cut)
		if first_decoded == null:
			first_decoded = decoded
	if first_decoded != null:
		_five_controls(context, first_decoded, cut)
	context.state(FIVE_FRAMES, _five_original_state(FIVE_FRAMES, cut))


func _five_sample(player: int, frame: int) -> PackedByteArray:
	var key: int = frame * 8 + player
	if _five_samples.has(key):
		return _five_samples[key]
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(_width)
	var base: int = (FIVE_SEED % 251) + frame * 37 + player * 53
	for index: int in _width:
		bytes[index] = (base + index * 13) % 251
	_five_samples[key] = bytes
	return bytes


func _five_prefix_value(player: int, frames: int) -> int:
	if frames <= 0:
		return 0
	if not _five_prefix.has(player):
		var totals: Array[int] = []
		var total: int = 0
		for frame: int in FIVE_FRAMES:
			for byte: int in _five_sample(player, frame):
				total += byte
			totals.append(total)
		_five_prefix[player] = totals
	var row: Array = _five_prefix[player]
	return int(row[mini(frames, row.size()) - 1])


func _five_original_state(boundary: int, cut: int) -> PackedByteArray:
	var state: PackedByteArray = PackedByteArray()
	state.resize(8 * (FIVE_PLAYERS + 1))
	state.encode_s64(0, boundary)
	for slot: int in FIVE_PLAYERS:
		var value: int = 0
		if slot == FIVE_TARGET:
			value = _five_prefix_value(slot, mini(boundary, cut + 1))
			var frozen: int = maxi(0, boundary - (cut + 1))
			if frozen > 0:
				var cut_sum: int = _five_prefix_value(slot, cut + 1) - _five_prefix_value(slot, cut)
				value += (cut_sum + STATUS_BONUS * (slot + 1)) * frozen
		else:
			value = _five_prefix_value(slot, boundary)
		state.encode_s64(8 * (slot + 1), value)
	return state


func _five_inputs(mesh: Dictionary, peer_index: int) -> Array[Driver.LocalInput]:
	var result: Array[Driver.LocalInput] = []
	var frame: int = mesh.peers[peer_index].status().current_frame
	result.append(Driver.LocalInput.new(peer_index, frame, _five_sample(peer_index, frame)))
	return result


func _five_roll(seq: int, from_peer: int, to_peer: int) -> int:
	var value: int = (FIVE_SEED + seq * 1000003 + from_peer * 7919 + to_peer * 104729) & 0x7fffffff
	value = ((value ^ (value >> 13)) * 1274126177) & 0x7fffffff
	value = (value ^ (value >> 16)) & 0x7fffffff
	return value % 100


func _five_play(context: RefCounted, mesh: Dictionary, frames: int, active: Array[int]) -> void:
	for _frame: int in frames:
		mesh.now += 1000
		for index: int in active:
			context.equal(mesh.peers[index].step(mesh.now, _five_inputs(mesh, index)).code, Types.Code.OK, "five-player peer advances")
		for _round: int in 2:
			_five_deliver(context, mesh, _drain(mesh), active)


func _five_deliver(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary], active: Array[int]) -> void:
	var immediate: Array[Dictionary] = []
	var delayed: Array[Dictionary] = []
	for packet: Dictionary in packets:
		if not active.has(int(packet.to)):
			continue
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
		context.equal(decoded.code, T.Code.OK, "five-player transport carries actual encoded packets")
		var kind: int = decoded.message.kind if decoded.code == T.Code.OK else 0
		var seq: int = int(mesh.seq)
		mesh.seq = seq + 1
		var action: String = "deliver"
		if decoded.code == T.Code.OK and kind == T.Kind.GOODBYE:
			action = "deliver"
		elif decoded.code == T.Code.OK and kind == T.Kind.INPUT and int(packet.from) == FIVE_TARGET:
			var end_frame: int = decoded.message.start_frame + decoded.message.frame_count - 1
			if end_frame >= FIVE_BEFORE_DROP - 1:
				if int(packet.to) == FIVE_BY and not bool(mesh.target_drop_done):
					mesh.target_drop_done = true
					action = "drop"
				else:
					action = "deliver"
			elif int(packet.to) == FIVE_BY:
				action = "deliver"
		else:
			var roll: int = _five_roll(seq, int(packet.from), int(packet.to))
			if roll < FIVE_LOSS:
				action = "drop"
			elif roll < FIVE_LOSS + FIVE_REORDER:
				action = "hold"
		if action == "drop":
			mesh.dropped = int(mesh.dropped) + 1
			var dropped_kinds: Dictionary = mesh.dropped_kinds
			dropped_kinds[kind] = int(dropped_kinds.get(kind, 0)) + 1
			continue
		var order: int = immediate.size() + delayed.size()
		var entry: Dictionary = { "packet": packet, "index": order, "kind": kind }
		if action == "hold":
			delayed.append(entry)
		else:
			immediate.append(entry)
	var max_immediate: int = -1
	for entry: Dictionary in immediate:
		max_immediate = maxi(max_immediate, int(entry.index))
		_five_send(context, mesh, entry)
	for entry: Dictionary in delayed:
		if int(entry.index) < max_immediate:
			mesh.reordered = int(mesh.reordered) + 1
			var reordered_kinds: Dictionary = mesh.reordered_kinds
			reordered_kinds[int(entry.kind)] = int(reordered_kinds.get(int(entry.kind), 0)) + 1
		_five_send(context, mesh, entry)


func _five_send(context: RefCounted, mesh: Dictionary, entry: Dictionary) -> void:
	var packet: Dictionary = entry.packet
	if int(entry.kind) == T.Kind.DROP_BARRIER:
		var decoded: T.Result = Codec.decode(packet.bytes, _limits(mesh.count))
		if decoded.code == T.Code.OK and decoded.message.phase == FiveDrop.Phase.BACKFILL and decoded.message.stage == FiveDrop.Stage.HISTORY:
			mesh.backfill = int(mesh.backfill) + 1
	context.equal(mesh.peers[int(packet.to)].receive(packet.bytes, _id(int(packet.from)), mesh.now), I.Code.OK, "deliver five-player encoded packet")


func _five_detect(context: RefCounted, mesh: Dictionary, survivors: Array[int], elapsed: int) -> void:
	var waited: int = 0
	while waited < elapsed:
		mesh.now += 1000
		waited += 1000
		for survivor: int in survivors:
			context.equal(mesh.peers[survivor].poll(mesh.now), I.Code.OK, "five-player survivor services the drop")
		_five_deliver(context, mesh, _drain(mesh), survivors)
		if _five_settled(mesh, survivors):
			break


func _five_settled(mesh: Dictionary, survivors: Array[int]) -> bool:
	for survivor: int in survivors:
		if not mesh.cuts.has(survivor):
			return false
		var barrier: Variant = mesh.peers[survivor]._drops.barrier(_id(FIVE_TARGET).hex_encode())
		if barrier == null or barrier.state != FiveDrop.COMMITTED:
			return false
		if mesh.peers[survivor]._core.frozen_frame(FIVE_TARGET) < 0:
			return false
	return true


func _five_snapshot_exposed(context: RefCounted, mesh: Dictionary, survivors: Array[int]) -> Dictionary:
	var snapshots: Dictionary = { }
	for survivor: int in survivors:
		var peer: Peer = mesh.peers[survivor]
		context.equal(peer.recover(mesh.now).code, Types.Code.OK, "finalize exposed survivor history before departure")
		var confirmed: int = peer.status().confirmed_frame
		context.equal(confirmed >= 0, true, "each survivor exposes a confirmed prefix before departure")
		var rows: Dictionary = { }
		for frame: int in range(confirmed + 1):
			var row: Types.FrameInputs = peer.confirmed_inputs(frame)
			if row == null:
				continue
			var cells: Array[Dictionary] = []
			for slot: int in FIVE_PLAYERS:
				var input: Types.InputResult = row.read(slot)
				cells.append({ "bytes": input.bytes.duplicate(), "status": input.status })
			rows[frame] = cells
		context.equal(rows.size() > 0, true, "each survivor exposes finalized rows before departure")
		snapshots[survivor] = { "exposed": confirmed, "rows": rows }
	return snapshots


func _five_settle(context: RefCounted, mesh: Dictionary, survivors: Array[int]) -> void:
	for _round: int in FIVE_SETTLE_ROUNDS:
		var done: bool = true
		for survivor: int in survivors:
			mesh.now += 1000
			context.equal(mesh.peers[survivor].recover(mesh.now).code, Types.Code.OK, "settle survivor history without advancing")
			_five_deliver(context, mesh, _drain(mesh), survivors)
			var peer: Peer = mesh.peers[survivor]
			if peer.status().confirmed_frame < FIVE_FRAMES - 1 or peer.recording_status().finalized_frames < FIVE_FRAMES:
				done = false
		if done:
			return
		mesh.now += 50000


func _five_verify_recording(context: RefCounted, decoded: Replay, cut: int, snapshot: Dictionary, survivor: int) -> void:
	var rows: Dictionary = snapshot.rows
	for frame: int in rows:
		var cells: Array = rows[frame]
		var decoded_row: Types.FrameInputs = decoded.inputs(frame)
		context.equal(decoded_row != null, true, "the recording keeps every pre-departure confirmed row")
		if decoded_row == null:
			continue
		for slot: int in FIVE_PLAYERS:
			var input: Types.InputResult = decoded_row.read(slot)
			context.equal(input.bytes, cells[slot].bytes, "survivor %d keeps pre-departure confirmed bytes below the cut" % survivor)
			context.equal(input.status, cells[slot].status, "survivor %d keeps pre-departure confirmed status below the cut" % survivor)
	for frame: int in FIVE_FRAMES:
		var row: Types.FrameInputs = decoded.inputs(frame)
		context.equal(row != null, true, "the recording supplies every frame row")
		if row == null:
			continue
		for slot: int in FIVE_PLAYERS:
			var expected_frame: int = frame if slot != FIVE_TARGET or frame <= cut else cut
			var input: Types.InputResult = row.read(slot)
			context.equal(input.bytes, _five_sample(slot, expected_frame), "survivor %d keeps original or repeated cut bytes" % survivor)
			var expected_status: int = Queue.Status.DISCONNECTED if slot == FIVE_TARGET and frame > cut else Queue.Status.CONFIRMED
			context.equal(input.status, expected_status, "survivor %d keeps confirmed history and disconnected suffix" % survivor)


func _five_play_decoded(context: RefCounted, decoded: Replay, cut: int) -> void:
	for expert: bool in [false, true]:
		var player: Player = Player.new()
		var game: RecordingGame = RecordingGame.new(decoded.player_count())
		var bound: int = 8 * (decoded.player_count() + 1)
		var configured: int = player.configure_expert(decoded, bound) if expert else player.configure(decoded, game, bound)
		context.equal(configured, Types.Code.OK, "configure decoded five-player callback/expert playback")
		for boundary: int in FIVE_FRAMES + 1:
			context.equal(_dispatch(player, game) if expert else player.step(), Types.Code.OK, "five-player replay boundary matches")
			context.equal(game.bytes(), _five_original_state(mini(boundary + 1, FIVE_FRAMES), cut), "five-player replay matches original state and frozen suffix")
		context.equal(player.is_final_state_validated(), true, "the decoded recording validates the captured terminal state")
		context.equal(player.is_complete(), true, "the decoded five-player playback completes")
		context.equal(_dispatch(player, game) if expert else player.step(), Types.Code.FRAME_EXHAUSTED, "terminal verification consumes no extra input")


func _five_controls(context: RefCounted, decoded: Replay, cut: int) -> void:
	var pre_cut: int = maxi(cut - 1, 0)
	var changed_pre: Replay = decoded.owned_copy()
	var width: int = changed_pre.input_width()
	var players: int = changed_pre.player_count()
	changed_pre._inputs[(pre_cut * players + FIVE_TARGET) * width] ^= 1
	_five_rebuild_digest(changed_pre, pre_cut)
	_five_expect_desync(context, changed_pre, cut, pre_cut + 1, "the pre-cut rewrite is detected")
	var suffix: int = cut + 1
	var changed_suffix: Replay = decoded.owned_copy()
	changed_suffix._statuses[suffix * players + FIVE_TARGET] = Queue.Status.CONFIRMED
	_five_rebuild_digest(changed_suffix, suffix)
	_five_expect_desync(context, changed_suffix, cut, suffix + 1, "the disconnected suffix status is detected")


func _five_rebuild_digest(changed: Replay, frame: int) -> void:
	var digest: PackedByteArray = changed.computed_input_digest(frame)
	for index: int in Replay.DIGEST_BYTES:
		changed._digests[frame * Replay.DIGEST_BYTES + index] = digest[index]


func _five_expect_desync(context: RefCounted, changed: Replay, cut: int, stop: int, label: String) -> void:
	var decoded: Replay = Replay.new()
	context.equal(decoded.decode(changed.to_bytes()), Replay.DecodeCode.OK, label + ": serialized control reaches the decoder")
	var player: Player = Player.new()
	var game: RecordingGame = RecordingGame.new(decoded.player_count())
	var bound: int = 8 * (decoded.player_count() + 1)
	context.equal(player.configure(decoded, game, bound), Types.Code.OK, label + ": control playback configures")
	for _boundary: int in stop:
		context.equal(player.step(), Types.Code.OK, label + ": control advances through matching boundaries")
	context.equal(game.bytes() != _five_original_state(stop, cut), true, label + ": mutation changes the canonical state")
	context.equal(player.step(), Types.Code.DESYNC, label + ": corruption fails at its owning comparison")
	context.equal(player.failure_frame(), stop, label + ": failure names the exact bad boundary")
	context.equal(player.failure_comparison(), "state_checksum", label + ": status-sensitive state comparison catches the rewrite")
	context.equal(player.is_complete(), false, label + ": corrupted controls cannot complete")
