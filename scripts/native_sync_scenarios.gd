extends RefCounted

const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Writer = preload("res://addons/fortress_rollback/core/snapshot_writer.gd")
const Reader = preload("res://addons/fortress_rollback/core/snapshot_reader.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const FRAMES: int = 48

var runs: Array[Dictionary] = []
var controls: Array[Dictionary] = []


class CheckedGame extends Simulation:
	var expected: Array[PackedByteArray] = []
	var save_frames: PackedInt32Array = PackedInt32Array()
	var load_frames: PackedInt32Array = PackedInt32Array()
	var advance_frames: PackedInt32Array = PackedInt32Array()
	var bad_save_frame: int = -1
	var control: String = ""
	var owner: WeakRef
	var canceled_reader: Reader
	var expired_inside_cancel: bool = false
	var recursive_code: int = -1


	func save_state(saved_frame: int, writer: Writer) -> Driver.SaveResult:
		save_frames.append(saved_frame)
		var result: Driver.SaveResult = super(saved_frame, writer)
		if saved_frame < 0 or saved_frame >= expected.size() or writer._written_copy() != expected[saved_frame]:
			if bad_save_frame < 0:
				bad_save_frame = saved_frame
		return result


	func load_state(saved_frame: int, reader: Reader) -> bool:
		load_frames.append(saved_frame)
		if control in ["cancel", "cancel_busy"]:
			var driver: Driver = owner.get_ref()
			canceled_reader = reader
			driver.terminate(Types.Code.BUSY if control == "cancel_busy" else Types.Code.TERMINATED)
			driver.terminate(Types.Code.CALLBACK_FAILED)
			expired_inside_cancel = reader.read_bytes(1).code == Reader.Code.EXPIRED_VIEW
			var empty_row: Array[PackedByteArray] = []
			recursive_code = driver.step_local(0, empty_row).code
			return true
		if control == "load":
			return false
		if not super(saved_frame, reader):
			return false
		if load_frames.size() == 1:
			if control == "prng":
				rng_state = 0
			elif control == "event":
				pending_frame[0] = -1
		return true


	func simulate_frame(input_frame: int, inputs: Types.FrameInputs) -> bool:
		advance_frames.append(input_frame)
		for slot: int in inputs.player_count():
			var result: Types.InputResult = inputs.read(slot)
			if result.status != Types.Queue.Status.CONFIRMED or result.bytes != _sample(slot, input_frame):
				return false
		return super(input_frame, inputs)


	static func _sample(slot: int, frame: int) -> PackedByteArray:
		return PackedByteArray([(slot * 5 + frame * 3) % 16, 0, 0, 0])


func run(rosters: PackedInt32Array) -> bool:
	runs.clear()
	controls.clear()
	var adapter: Driver.Native = Driver.Native.new()
	var game: CheckedGame = CheckedGame.new(2, Driver.Native.INPUT_BYTES)
	var mixed_roster: int = adapter.configure(PackedInt32Array([0, 1]), game, game.snapshot_bytes(), Callable(), true)
	if mixed_roster != Types.Code.INVALID_CONFIGURATION:
		printerr("Sync accepted a remote endpoint with code %d" % mixed_roster)
		return false
	for players: int in rosters:
		var expected: Array[PackedByteArray] = _expected(players)
		if expected.size() != FRAMES + 1 or not _qualify(players, expected) or not _qualify(players, expected):
			return false
		if runs[-2] != runs[-1]:
			return _failed(players, "", "repeated callback evidence differs")
		print("Native sync slots=%d frames=%d canonical=pass repeats=2" % [players, FRAMES])
	for control: String in ["cancel_busy", "prng", "event", "load", "cancel"]:
		if not _qualify(2, _expected(2), control):
			return false
	return true


func _qualify(players: int, expected: Array[PackedByteArray], control: String = "") -> bool:
	var game: CheckedGame = CheckedGame.new(players, Driver.Native.INPUT_BYTES)
	var driver: Driver = Driver.new()
	game.expected = expected
	game.control = control
	game.owner = weakref(driver)
	if driver.configure_native_sync_test(players, game, game.snapshot_bytes()) != Types.Code.OK:
		return _failed(players, control, "configuration failed")
	var local_slots: PackedInt32Array = PackedInt32Array(range(players))
	if driver.local_players() != local_slots or driver.status().current_frame != 0 or driver.status().confirmed_frame != -1:
		return _failed(players, control, "initial roster or frontier")
	if driver.configure_native_sync_test(9, game, game.snapshot_bytes()) != Types.Code.INVALID_CONFIGURATION:
		return _failed(players, control, "invalid replacement")
	if driver.receive_native(1, PackedByteArray([1])) or not driver.drain_native_packets().is_empty():
		return _failed(players, control, "local sync accepted transport work")
	var invalid_row: Array[PackedByteArray] = _row(players, 0)
	invalid_row[players - 1] = PackedByteArray([1])
	if driver.step_local(FRAMES + 1, invalid_row).code != Types.Code.INPUT_WIDTH or not game.advance_frames.is_empty() or not game.save_frames.is_empty():
		return _failed(players, control, "invalid row started a step")
	var notices: Array[Vector3i] = []
	driver.step_completed.connect(
		func(code: int, before: int, after: int) -> void:
			notices.append(Vector3i(code, before, after)),
	)
	for frame: int in FRAMES:
		var row: Array[PackedByteArray] = _row(players, frame)
		var result: Driver.StepResult = driver.step_local(frame, row)
		if result.frame_before != frame or notices.size() != frame + 1 or notices[frame] != Vector3i(result.code, frame, result.frame_after):
			return _failed(players, control, "step notification at frame %d: code=%d reason=%d notifications=%d" % [frame, result.code, result.reason, notices.size()])
		if result.code != Types.Code.OK:
			return _terminal(driver, game, result, row, notices, players, control)
		if result.frame_after != frame + 1 or driver.status().confirmed_frame != frame:
			return _failed(players, control, "wrong frame or confirmation at %d" % frame)
		if control.is_empty() and (game.canonical_bytes() != expected[frame + 1] or game.bad_save_frame >= 0):
			return _failed(players, control, "canonical divergence at %d" % (frame + 1))
	if not control.is_empty():
		return _failed(players, control, "control reached the end of the input log")
	var stats: Types.Statistics = driver.statistics()
	if (
		stats.advanced_frames != FRAMES or game.load_frames.is_empty() or stats.rollback_count != game.load_frames.size() \
				or stats.max_rollback_depth != 2
		or stats.resimulated_frames != game.advance_frames.size() - FRAMES
	) \
			or stats.resimulated_frames != 2 * game.load_frames.size():
		return _failed(players, control, "no observed two-frame rollback")
	runs.append(
		{
			"players": players,
			"frames": FRAMES,
			"confirmed": driver.status().confirmed_frame,
			"saves": Array(game.save_frames),
			"loads": Array(game.load_frames),
			"advances": Array(game.advance_frames),
			"resimulated": stats.resimulated_frames,
			"max_depth": stats.max_rollback_depth,
			"final_state": game.canonical_bytes().hex_encode(),
		}
	)
	return true


func _terminal(driver: Driver, game: CheckedGame, result: Driver.StepResult, row: Array[PackedByteArray], notices: Array[Vector3i], players: int, control: String) -> bool:
	var frame: int = result.frame_before
	var reason: int = Types.Code.DESYNC
	var failure_frame: int = game.bad_save_frame
	var failure_kind: int = -1
	var canceled: bool = control in ["cancel", "cancel_busy"]
	if control == "load" or canceled:
		reason = Types.Code.CALLBACK_FAILED if control == "load" else (Types.Code.BUSY if control == "cancel_busy" else Types.Code.TERMINATED)
		failure_frame = 1
		failure_kind = Types.Kind.LOAD
	var code: int = Types.Code.TERMINATED if canceled else reason
	if (
		control.is_empty() or failure_frame < 0 or result.code != code or result.reason != reason or result.failure_frame != failure_frame \
				or result.failure_kind != failure_kind
		or result.frame_after != frame or game.advance_frames.has(frame)
	):
		return _failed(
			players,
			control,
			"code=%d reason=%d failure=%d kind=%d before=%d after=%d first_bad=%d"
			% [result.code, result.reason, result.failure_frame, result.failure_kind, result.frame_before, result.frame_after, game.bad_save_frame],
		)
	if control in ["prng", "event"] and (failure_frame != 2 or frame != 4 or game.load_frames.is_empty() or game.load_frames[0] != 1):
		return _failed(players, control, "divergence was not localized after the modified restore")
	if (control == "load" or canceled) and (game.load_frames != PackedInt32Array([1]) or game.advance_frames.size() != frame):
		return _failed(players, control, "requests ran after the failed load")
	if canceled and (not game.expired_inside_cancel or game.canceled_reader.read_bytes(1).code != Reader.Code.EXPIRED_VIEW or game.recursive_code != Types.Code.BUSY):
		return _failed(players, control, "canceled load retained its view or allowed reentry")
	var counts: Array[int] = [game.save_frames.size(), game.load_frames.size(), game.advance_frames.size()]
	var retry: Driver.StepResult = driver.step_local(frame + 1, row)
	var retry_notified: bool = notices.size() == frame + 2 and notices[frame + 1] == Vector3i(Types.Code.TERMINATED, frame, frame)
	if (
		not retry_notified or retry.code != Types.Code.TERMINATED \
				or Vector3i(retry.reason, retry.failure_frame, retry.failure_kind) != Vector3i(reason, failure_frame, failure_kind) \
				or retry.frame_before != frame
		or retry.frame_after != frame or counts != [game.save_frames.size(), game.load_frames.size(), game.advance_frames.size()]
	):
		return _failed(players, control, "terminal retry differs: code=%d reason=%d notifications=%d" % [retry.code, retry.reason, notices.size()])
	controls.append(
		{
			"control": control,
			"result": Types.reason_text(code),
			"reason": Types.reason_text(reason),
			"failure_frame": failure_frame,
			"kind": failure_kind,
			"step": frame,
			"before": result.frame_before,
			"after": result.frame_after,
			"confirmed": driver.status().confirmed_frame,
			"advances": Array(game.advance_frames),
			"saves": Array(game.save_frames),
			"loads": Array(game.load_frames),
			"expired": game.expired_inside_cancel,
			"retry_code": Types.reason_text(retry.code),
		}
	)
	print("Native sync control=%s result=%s failure_frame=%d kind=%d step=%d" % [control, Types.reason_text(code), failure_frame, failure_kind, frame])
	return true


func _expected(players: int) -> Array[PackedByteArray]:
	var game: Simulation = Simulation.new(players, Driver.Native.INPUT_BYTES)
	var result: Array[PackedByteArray] = [game.canonical_bytes()]
	var statuses: PackedInt32Array = PackedInt32Array()
	statuses.resize(players)
	statuses.fill(Types.Queue.Status.CONFIRMED)
	for frame: int in FRAMES:
		if not game.simulate_frame(frame, Types.FrameInputs.new(_row(players, frame), statuses)):
			return []
		result.append(game.canonical_bytes())
	return result


static func _row(players: int, frame: int) -> Array[PackedByteArray]:
	var row: Array[PackedByteArray] = []
	for slot: int in players:
		row.append(CheckedGame._sample(slot, frame))
	return row


func _failed(players: int, control: String, reason: String) -> bool:
	printerr("Native sync failed slots=%d control=%s: %s" % [players, control, reason])
	return false
