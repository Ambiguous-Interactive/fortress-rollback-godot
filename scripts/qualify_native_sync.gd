extends SceneTree

const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Writer = preload("res://addons/fortress_rollback/core/snapshot_writer.gd")
const Reader = preload("res://addons/fortress_rollback/core/snapshot_reader.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const FRAMES: int = 48


class CheckedGame extends Simulation:
	var expected: Array[PackedByteArray] = []
	var save_frames: PackedInt32Array = PackedInt32Array()
	var load_frames: PackedInt32Array = PackedInt32Array()
	var advances: int = 0
	var bad_save_frame: int = -1
	var control: String = ""
	var owner: WeakRef
	var expired_inside_cancel: bool = false

	func save_state(saved_frame: int, writer: Writer) -> Driver.SaveResult:
		save_frames.append(saved_frame)
		if saved_frame >= expected.size() or canonical_bytes() != expected[saved_frame]:
			if bad_save_frame < 0:
				bad_save_frame = saved_frame
		return super(saved_frame, writer)

	func load_state(saved_frame: int, reader: Reader) -> bool:
		load_frames.append(saved_frame)
		if control == "cancel":
			var driver: Driver = owner.get_ref()
			driver.terminate()
			expired_inside_cancel = reader.read_bytes(1).code == Reader.Code.EXPIRED_VIEW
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
		advances += 1
		for slot: int in inputs.player_count():
			var result: Types.InputResult = inputs.read(slot)
			if result.status != Types.Queue.Status.CONFIRMED or result.bytes != _sample(slot, input_frame):
				return false
		return super(input_frame, inputs)



	static func _sample(slot: int, frame: int) -> PackedByteArray:
		return PackedByteArray([(slot * 5 + frame * 3) % 16, 0, 0, 0])


func _initialize() -> void:
	if "--legacy-addon" in OS.get_cmdline_user_args():
		var game: CheckedGame = CheckedGame.new(2, Driver.Native.INPUT_BYTES)
		var driver: Driver = Driver.new()
		if driver.configure_native(PackedInt32Array([0, 1]), game, game.snapshot_bytes()) != Types.Code.OK \
				or driver.configure_native_sync_test(2, game, game.snapshot_bytes()) != Types.Code.UNSUPPORTED \
				or driver.local_players() != PackedInt32Array([0]) or not driver.uses_native_backend():
			printerr("Legacy addon lost its attached peer driver")
			quit(1)
			return
		print("Legacy native addon refused sync and retained peer configuration")
		quit(0)
		return
	var adapter: Driver.Native = Driver.Native.new()
	var game: CheckedGame = CheckedGame.new(2, Driver.Native.INPUT_BYTES)
	var mixed_roster: int = adapter.configure(PackedInt32Array([0, 1]), game, game.snapshot_bytes(), Callable(), true)
	if mixed_roster != Types.Code.INVALID_CONFIGURATION:
		printerr("Sync accepted a remote endpoint with code %d" % mixed_roster)
		quit(1)
		return
	for players: int in range(2, 9):
		var expected: Array[PackedByteArray] = _expected(players)
		if expected.size() != FRAMES + 1 or not _qualify(players, expected) or not _qualify(players, expected):
			quit(1)
			return
		print("Native sync slots=%d frames=%d canonical=pass repeats=2" % [players, FRAMES])
	for control: String in ["prng", "event", "load", "cancel"]:
		if not _qualify(2, _expected(2), control):
			quit(1)
			return
	quit(0)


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
	if driver.step_local(FRAMES + 1, invalid_row).code != Types.Code.INPUT_WIDTH or game.advances != 0 or not game.save_frames.is_empty():
		return _failed(players, control, "invalid row started a step")
	var codes: Array[int] = []
	driver.step_completed.connect(func(code: int, _before: int, _after: int) -> void: codes.append(code))
	for frame: int in FRAMES:
		var row: Array[PackedByteArray] = _row(players, frame)
		var result: Driver.StepResult = driver.step_local(frame, row)
		if result.frame_before != frame or codes.size() != frame + 1 or codes[frame] != result.code:
			return _failed(players, control, "step notification at frame %d" % frame)
		if result.code != Types.Code.OK:
			return _terminal(driver, game, result, row, frame, players, control)
		if result.frame_after != frame + 1 or driver.status().confirmed_frame != frame:
			return _failed(players, control, "wrong frame or confirmation at %d" % frame)
		if control.is_empty() and (game.canonical_bytes() != expected[frame + 1] or game.bad_save_frame >= 0):
			return _failed(players, control, "canonical divergence at %d" % (frame + 1))
	if not control.is_empty():
		return _failed(players, control, "control reached the end of the input log")
	var stats: Types.Statistics = driver.statistics()
	if stats.advanced_frames != FRAMES or game.load_frames.is_empty() or stats.rollback_count != game.load_frames.size() \
			or stats.max_rollback_depth != 2 or stats.resimulated_frames != game.advances - FRAMES or stats.resimulated_frames <= 0:
		return _failed(players, control, "no observed two-frame rollback")
	return true


func _terminal(driver: Driver, game: CheckedGame, result: Driver.StepResult, row: Array[PackedByteArray], frame: int, players: int, control: String) -> bool:
	var reason: int = Types.Code.DESYNC
	var failure_frame: int = game.bad_save_frame
	var failure_kind: int = -1
	if control in ["load", "cancel"]:
		reason = Types.Code.TERMINATED if control == "cancel" else Types.Code.CALLBACK_FAILED
		failure_frame = 1
		failure_kind = Types.Kind.LOAD
	if control.is_empty() or failure_frame < 0 or result.code != reason or result.reason != reason or result.failure_frame != failure_frame \
			or result.failure_kind != failure_kind or result.frame_after != frame:
		return _failed(players, control, "code=%d reason=%d failure=%d kind=%d before=%d after=%d first_bad=%d" % [
			result.code, result.reason, result.failure_frame, result.failure_kind, result.frame_before, result.frame_after, game.bad_save_frame])
	if control in ["prng", "event"] and (game.load_frames.is_empty() or failure_frame <= game.load_frames[0]):
		return _failed(players, control, "divergence was not localized after the modified restore")
	if control in ["load", "cancel"] and (game.load_frames != PackedInt32Array([1]) or game.advances != frame):
		return _failed(players, control, "requests ran after the failed load")
	if control == "cancel" and not game.expired_inside_cancel:
		return _failed(players, control, "canceled load retained its view")
	var counts: Array[int] = [game.save_frames.size(), game.load_frames.size(), game.advances]
	var retry: Driver.StepResult = driver.step_local(frame + 1, row)
	if retry.code != reason or counts != [game.save_frames.size(), game.load_frames.size(), game.advances]:
		return _failed(players, control, "callback ran after the session stopped")
	print("Native sync control=%s result=%s failure_frame=%d kind=%d step=%d" % [control, Types.reason_text(reason), failure_frame, failure_kind, frame])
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
