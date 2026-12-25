extends RefCounted

const Game = preload("res://examples/integration/game.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const Player = preload("res://addons/fortress_rollback/core/replay_player.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Writer = preload("res://addons/fortress_rollback/core/snapshot_writer.gd")
const Reader = preload("res://addons/fortress_rollback/core/snapshot_reader.gd")
const FRAMES: int = 6
const CUT: int = 1
const TWO_CUT_FRAMES: int = 8
const TWO_CUT_ONE: int = 2
const TWO_CUT_TWO: int = 4


## A three-player game whose canonical state includes each remote slot's disconnected status.
class TwoCutGame:
	extends RefCounted
	## Frame plus three accumulated slot values; disconnected statuses add slot-specific bonuses.
	const SNAPSHOT_BYTES: int = 32
	const STATUS_BONUS: int = 100003
	var frame: int = 0
	var values: PackedInt64Array = PackedInt64Array([0, 0, 0])


	func canonical_bytes() -> PackedByteArray:
		var bytes: PackedByteArray = PackedByteArray()
		bytes.resize(SNAPSHOT_BYTES)
		bytes.encode_s64(0, frame)
		for slot: int in 3:
			bytes.encode_s64(8 * (slot + 1), values[slot])
		return bytes


	func save_state(saved_frame: int, writer: Writer) -> Driver.SaveResult:
		if saved_frame != frame:
			return Driver.SaveResult.new(false)
		var bytes: PackedByteArray = canonical_bytes()
		var hash: HashingContext = HashingContext.new()
		hash.start(HashingContext.HASH_MD5)
		hash.update(bytes)
		return Driver.SaveResult.new(writer.write_bytes(bytes) == Writer.Code.OK, hash.finish())


	func load_state(saved_frame: int, reader: Reader) -> bool:
		var loaded: Reader.ReadResult = reader.read_bytes(SNAPSHOT_BYTES)
		if loaded.code != Reader.Code.OK or not reader.is_complete() or loaded.bytes.size() != SNAPSHOT_BYTES:
			return false
		var bytes: PackedByteArray = loaded.bytes
		if bytes.decode_s64(0) != saved_frame or saved_frame < 0:
			return false
		frame = saved_frame
		for slot: int in 3:
			values[slot] = bytes.decode_s64(8 * (slot + 1))
		return true


	func simulate_frame(input_frame: int, inputs: Types.FrameInputs) -> bool:
		if input_frame != frame or inputs.player_count() != 3:
			return false
		for slot: int in 3:
			var sample: Types.InputResult = inputs.read(slot)
			if sample.code != Types.Code.OK or sample.bytes.size() != 1:
				return false
			values[slot] += sample.bytes[0]
			if sample.status == Queue.Status.DISCONNECTED:
				values[slot] += STATUS_BONUS * (slot + 1)
		frame += 1
		return true


## A game that acts on a disconnect as well as the departed player's buttons.
class StatusGame:
	extends Game
	var owner: WeakRef
	var exported_during_repair: Array[int] = []


	func _observe_export() -> void:
		if owner != null:
			exported_during_repair.append(owner.get_ref().replay().frame_count())


	func load_state(saved_frame: int, reader: Reader) -> bool:
		_observe_export()
		return super.load_state(saved_frame, reader)


	func simulate_frame(input_frame: int, inputs: Types.FrameInputs) -> bool:
		_observe_export()
		if not super.simulate_frame(input_frame, inputs):
			return false
		if inputs.read(1).status == Queue.Status.DISCONNECTED:
			x[0] += 1
		return true


func cases() -> PackedStringArray:
	return PackedStringArray(["retained_freeze", "certified_freeze", "predicted_retained_freeze", "predicted_certified_freeze", "failed_recovery_fence", "two_cut_drops"])


func run_case(name: String, context: RefCounted) -> void:
	if name == "two_cut_drops":
		_two_cut_drops(context)
	else:
		_staged_drop(context, name.ends_with("certified_freeze"), name.begins_with("predicted_"), name == "failed_recovery_fence")
	context.finish()


func _remote(frame: int) -> PackedByteArray:
	return PackedByteArray([Game.RIGHT if frame % 2 else Game.LEFT])


# Value: protects=only finalized drop history is exported; fails_when=receipt staging leaks or freezes leave old rows/checksums;
# why_new=ordinary recording never freezes below its staged prefix; seam=none
func _staged_drop(context: RefCounted, certified: bool, predicted: bool, failed_recovery: bool) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.local_players = PackedInt32Array([0])
	config.max_snapshot_bytes = Game.SNAPSHOT_BYTES
	config.replay_max_frames = FRAMES
	config.storage_budget_bytes = config.required_storage_bytes()
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure a bounded recorded session")
	context.equal(session.set_confirmation_limit(-1).code, Types.Code.OK, "enable mesh confirmation before simulation")
	var game: StatusGame = StatusGame.new()
	var driver: Driver = Driver.new(session, game)
	for frame: int in range(FRAMES):
		if not predicted or frame <= CUT:
			context.equal(session.receive_input(1, frame, _remote(frame)).code, Types.Code.OK, "deliver varying remote actual input")
		context.equal(driver.step(frame, [Driver.LocalInput.new(0, frame, PackedByteArray([Game.RIGHT]))]).code, Types.Code.OK, "simulate actual receipts")
		if frame == CUT:
			context.equal(session.set_confirmation_limit(CUT).code, Types.Code.OK, "hold mesh agreement below later receipts")
	var before: Replay = session.replay()
	context.equal(before.frame_count(), CUT + 1, "private receipt staging does not expose unconfirmed rows")
	var frozen_value: PackedByteArray = _remote(CUT - 1 if certified else CUT)
	var freeze: int = session.freeze_player_with_value(1, CUT, frozen_value) if certified else session.freeze_player(1, CUT)
	context.equal(freeze, Types.Code.OK, "freeze the departed slot below the receipt-staged prefix")
	context.equal(session.set_confirmation_limit(FRAMES - 1).code, Types.Code.OK, "survivors agree the final frontier")
	context.equal(session.status().pending_rollback_frame, CUT + 1, "the changed tail still needs simulation repair")
	context.equal(session.replay().frame_count(), CUT + 1, "unrepaired rows remain private despite mesh confirmation")
	if failed_recovery:
		_failed_recovery(context, session, config)
		return
	game.owner = weakref(session)
	context.equal(driver.recover(FRAMES).code, Types.Code.OK, "correct the tail without a forward sample")
	game.owner = null
	context.equal(game.exported_during_repair.is_empty(), false, "actual recovery callbacks inspect the public replay")
	for frames: int in game.exported_during_repair:
		context.equal(frames, CUT + 1, "reentrant exports exclude the tail until every repair callback succeeds")
	context.equal(session.status().current_frame, FRAMES, "recovery preserves the exact last frame")
	var recording: Replay = session.replay()
	context.equal(recording.frame_count(), FRAMES, "recovery publishes the complete retained tail")
	context.equal(recording.skipped_frames(), 0, "staged history survives without neutral substitution")
	var expected: StatusGame = StatusGame.new()
	var prefixes: Array[PackedByteArray] = []
	for frame: int in range(FRAMES):
		var hash: HashingContext = HashingContext.new()
		hash.start(HashingContext.HASH_MD5)
		hash.update(expected.canonical_bytes())
		context.bytes_equal(recording.checksum(frame), hash.finish(), frame, "recording keeps each corrected pre-input checksum")
		var disconnected: bool = frame > CUT
		var remote: PackedByteArray = frozen_value if disconnected else _remote(frame)
		var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.DISCONNECTED if disconnected else Queue.Status.CONFIRMED])
		var inputs: Types.FrameInputs = recording.inputs(frame)
		context.equal(inputs.read(1).bytes, remote, "the replay tail repeats the certified value")
		context.equal(inputs.read(1).status, statuses[1], "the replay carries disconnect semantics")
		context.equal(expected.simulate_frame(frame, Types.FrameInputs.new([PackedByteArray([Game.RIGHT]), remote], statuses)), true, "advance independent frozen history")
		prefixes.append(expected.canonical_bytes())
	context.bytes_equal(game.canonical_bytes(), expected.canonical_bytes(), FRAMES, "live recovery matches independent status-sensitive history")
	context.equal(before.frame_count(), CUT + 1, "the earlier exported prefix remains caller owned")
	var decoded: Replay = Replay.new()
	context.equal(decoded.decode(recording.to_bytes()), Replay.DecodeCode.OK, "the corrected recording round-trips")
	var playback: StatusGame = StatusGame.new()
	var player: Player = Player.new()
	context.equal(player.configure(decoded, playback, Game.SNAPSHOT_BYTES), Types.Code.OK, "configure checksum-validated playback")
	for frame: int in range(FRAMES):
		context.equal(player.step(), Types.Code.OK, "play each corrected recorded frame")
		context.bytes_equal(playback.canonical_bytes(), prefixes[frame], frame + 1, "callback replay matches each original status-sensitive prefix")
		context.state(frame + 1, playback.canonical_bytes())
	context.equal(player.step(), Types.Code.FRAME_EXHAUSTED, "no stale pre-drop checksum survives playback")
	context.equal(player.checked_checksum_count(), FRAMES, "callback playback verifies every repaired input boundary")
	context.bytes_equal(playback.canonical_bytes(), expected.canonical_bytes(), FRAMES, "replay matches independent status-sensitive history")
	_expert_playback(context, decoded, expected, prefixes)
	context.state(FRAMES, playback.canonical_bytes())


# Value: protects=replay finalization waits for successful repair; fails_when=reset prediction exposes unrepaired or failed tail; why_new=export during LOAD; seam=none
func _failed_recovery(context: RefCounted, session: Session, config: Config) -> void:
	var opened: Types.Result = session.begin_recovery()
	context.equal(opened.code, Types.Code.READY, "expert recovery opens the repair batch")
	if opened.code != Types.Code.READY:
		return
	var request: Types.Request = opened.batch.next_request()
	context.equal(request.kind, Types.Kind.LOAD, "recovery starts by restoring the correction boundary")
	context.equal(session.replay().frame_count(), CUT + 1, "active LOAD cannot expose the unrepaired tail")
	context.equal(session.complete_request(request.batch_id, request.request_id, false).code, Types.Code.CALLBACK_FAILED, "a failed restore ends repair")
	context.equal(session.replay().frame_count(), CUT + 1, "terminal callback failure keeps the unrepaired tail private")
	context.equal(session.configure(config), Types.Code.OK, "fresh configuration replaces the failed lifetime")
	context.equal(session.replay().frame_count(), 0, "fresh configuration clears the replay repair fence")
	var driver: Driver = Driver.new(session, StatusGame.new())
	for frame: int in range(CUT + 2):
		context.equal(session.receive_input(1, frame, _remote(frame)).code, Types.Code.OK, "fresh lifetime receives actual inputs")
		context.equal(driver.step(frame, [Driver.LocalInput.new(0, frame, PackedByteArray([Game.RIGHT]))]).code, Types.Code.OK, "fresh lifetime advances")
	context.equal(session.replay().frame_count(), CUT + 2, "the prior repair fence cannot cap a fresh lifetime")


func _expert_playback(context: RefCounted, recording: Replay, expected: StatusGame, prefixes: Array[PackedByteArray]) -> void:
	var player: Player = Player.new()
	var game: StatusGame = StatusGame.new()
	context.equal(player.configure_expert(recording, Game.SNAPSHOT_BYTES), Types.Code.OK, "configure expert replay with checksum validation")
	for frame: int in range(FRAMES):
		var opened: Types.Result = player.begin_advance()
		context.equal(opened.code, Types.Code.READY, "expert opens the next recorded frame")
		if opened.code != Types.Code.READY:
			return
		while true:
			var request: Types.Request = opened.batch.next_request()
			if request == null:
				break
			var checksum: PackedByteArray = PackedByteArray()
			var ok: bool = false
			if request.kind == Types.Kind.SAVE:
				var saved: Driver.SaveResult = game.save_state(request.frame, request.writer)
				ok = saved.ok
				checksum = saved.checksum
			else:
				ok = game.simulate_frame(request.frame, request.inputs)
			var completed: Types.Result = player.complete_request(request.batch_id, request.request_id, ok, checksum)
			context.equal(completed.code, Types.Code.OK, "expert applies the recorded statuses and validates checksums")
			if completed.code != Types.Code.OK:
				return
		context.bytes_equal(game.canonical_bytes(), prefixes[frame], frame + 1, "expert replay matches each original status-sensitive prefix")
		context.state(frame + 1, game.canonical_bytes())
	context.equal(player.begin_advance().code, Types.Code.FRAME_EXHAUSTED, "expert finishes exactly at the recorded tail")
	context.equal(player.checked_checksum_count(), FRAMES, "expert playback verifies every repaired input boundary")
	context.bytes_equal(game.canonical_bytes(), expected.canonical_bytes(), FRAMES, "expert matches independent status-sensitive history")


# Value: protects=independent frozen tails survive a second freeze and replay validation; fails_when=freeze rewrites another slot or loses status or checksums;
# why_new=existing drop replay freezes one remote slot only; seam=none
func _two_cut_drops(context: RefCounted) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.player_count = 3
	config.local_players = PackedInt32Array([0])
	config.check_distance = 0
	config.max_snapshot_bytes = TwoCutGame.SNAPSHOT_BYTES
	config.replay_max_frames = TWO_CUT_FRAMES
	config.storage_budget_bytes = config.required_storage_bytes()
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure a three-player two-cut session")
	context.equal(session.set_confirmation_limit(-1).code, Types.Code.OK, "enable mesh confirmation before two-cut simulation")
	var game: TwoCutGame = TwoCutGame.new()
	var driver: Driver = Driver.new(session, game)
	for frame: int in range(TWO_CUT_FRAMES):
		context.equal(session.receive_input(1, frame, _slot_input(1, frame)).code, Types.Code.OK, "deliver original slot one row")
		context.equal(session.receive_input(2, frame, _slot_input(2, frame)).code, Types.Code.OK, "deliver original slot two row")
		var local: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, frame, _slot_input(0, frame))]
		context.equal(driver.step(frame, local).code, Types.Code.OK, "simulate actual three-player receipts")
	var frozen_one: PackedByteArray = _slot_input(1, TWO_CUT_ONE)
	var frozen_two: PackedByteArray = PackedByteArray([0x5a])
	context.equal(frozen_one == frozen_two, false, "each dropped slot owns a distinct frozen value")
	context.equal(session.freeze_player(1, TWO_CUT_ONE), Types.Code.OK, "freeze slot one at cut one")
	context.equal(session.frozen_frame(1), TWO_CUT_ONE, "slot one records cut one")
	context.equal(session.freeze_player_with_value(2, TWO_CUT_TWO, frozen_two), Types.Code.OK, "freeze slot two at certified cut two")
	context.equal(session.frozen_frame(2), TWO_CUT_TWO, "slot two records cut two")
	context.equal(session.frozen_frame(1), TWO_CUT_ONE, "second freeze preserves slot one cut")
	context.equal(session.status().pending_rollback_frame, TWO_CUT_ONE + 1, "both cuts share the earliest correction boundary")
	context.equal(session.set_confirmation_limit(TWO_CUT_FRAMES - 1).code, Types.Code.OK, "survivors certify the recorded tail")
	context.equal(session.replay().frame_count(), TWO_CUT_ONE + 1, "unrepaired frozen tails remain private below the correction fence")
	context.equal(session.replay().skipped_frames(), 0, "the private two-cut prefix skips nothing")
	context.equal(driver.recover(TWO_CUT_FRAMES).code, Types.Code.OK, "repair both frozen tails without a forward sample")
	context.equal(session.status().current_frame, TWO_CUT_FRAMES, "two-cut recovery preserves the exact final boundary")
	context.equal(session.statistics().resimulated_frames, TWO_CUT_FRAMES - TWO_CUT_ONE - 1, "recovery resimulates every frame after the earliest cut")
	var recording: Replay = session.replay()
	context.equal(recording.frame_count(), TWO_CUT_FRAMES, "recovery publishes original and frozen two-cut rows")
	context.equal(recording.skipped_frames(), 0, "two-cut recording substitutes no neutral rows")
	var expected: TwoCutGame = TwoCutGame.new()
	var prefixes: Array[PackedByteArray] = []
	for frame: int in range(TWO_CUT_FRAMES):
		context.bytes_equal(recording.checksum(frame), _state_checksum(expected.canonical_bytes()), frame, "two-cut recording keeps each pre-input checksum")
		var one_disconnected: bool = frame > TWO_CUT_ONE
		var two_disconnected: bool = frame > TWO_CUT_TWO
		var one_bytes: PackedByteArray = frozen_one if one_disconnected else _slot_input(1, frame)
		var two_bytes: PackedByteArray = frozen_two if two_disconnected else _slot_input(2, frame)
		var row: Types.FrameInputs = recording.inputs(frame)
		context.equal(row.read(0).status, Queue.Status.CONFIRMED, "local slot stays confirmed at frame %d" % frame)
		context.equal(row.read(0).bytes, _slot_input(0, frame), "local slot keeps its original input at frame %d" % frame)
		context.equal(
			row.read(1).status,
			Queue.Status.DISCONNECTED if one_disconnected else Queue.Status.CONFIRMED,
			"slot one status switches strictly after cut one at frame %d" % frame,
		)
		context.equal(row.read(1).bytes, one_bytes, "slot one keeps original or frozen input at frame %d" % frame)
		context.equal(
			row.read(2).status,
			Queue.Status.DISCONNECTED if two_disconnected else Queue.Status.CONFIRMED,
			"slot two status switches strictly after cut two at frame %d" % frame,
		)
		context.equal(row.read(2).bytes, two_bytes, "slot two keeps original or frozen input at frame %d" % frame)
		if frame == TWO_CUT_ONE + 1:
			context.equal(row.read(1).bytes, frozen_one, "first frozen slot tail is not overwritten by the second freeze")
			context.equal(row.read(1).status, Queue.Status.DISCONNECTED, "first frozen slot tail keeps its disconnected status")
			context.equal(row.read(2).bytes, _slot_input(2, frame), "slot two still carries its original confirmed row at cut one plus one")
		if frame == TWO_CUT_TWO + 1:
			context.equal(row.read(1).bytes, frozen_one, "slot one frozen tail survives past cut two")
			context.equal(row.read(1).status, Queue.Status.DISCONNECTED, "slot one disconnected status survives past cut two")
			context.equal(row.read(2).bytes, frozen_two, "slot two tail repeats its own certified frozen value")
			context.equal(row.read(2).status, Queue.Status.DISCONNECTED, "slot two tail carries disconnected status")
		var expected_statuses: PackedInt32Array = PackedInt32Array(
			[
				Queue.Status.CONFIRMED,
				Queue.Status.DISCONNECTED if one_disconnected else Queue.Status.CONFIRMED,
				Queue.Status.DISCONNECTED if two_disconnected else Queue.Status.CONFIRMED,
			]
		)
		var expected_inputs: Array[PackedByteArray] = [_slot_input(0, frame), one_bytes, two_bytes]
		context.equal(expected.simulate_frame(frame, Types.FrameInputs.new(expected_inputs, expected_statuses)), true, "advance independent two-cut history at frame %d" % frame)
		prefixes.append(expected.canonical_bytes())
	context.bytes_equal(game.canonical_bytes(), expected.canonical_bytes(), TWO_CUT_FRAMES, "live state matches independent two-cut history")
	context.equal(recording.checksum(TWO_CUT_FRAMES).is_empty(), true, "recovery alone does not certify the terminal boundary")
	var terminal: PackedByteArray = _state_checksum(expected.canonical_bytes())
	var captured: Driver.StepResult = driver.capture_replay_boundary()
	context.equal(captured.code, Types.Code.OK, "capture the finalized two-cut terminal boundary")
	context.equal(captured.frame_before, TWO_CUT_FRAMES, "terminal capture starts at the final boundary")
	context.equal(captured.frame_after, TWO_CUT_FRAMES, "terminal capture does not advance")
	recording = session.replay()
	context.equal(recording.checksum(TWO_CUT_FRAMES), terminal, "captured terminal checksum matches independent final state")
	var encoded: PackedByteArray = recording.to_bytes()
	context.equal(encoded.decode_u16(4), Replay.TERMINAL_VERSION, "captured two-cut recording serializes as version six")
	var decoded: Replay = Replay.new()
	context.equal(decoded.decode(encoded), Replay.DecodeCode.OK, "decode the captured two-cut recording")
	context.equal(decoded.to_bytes(), encoded, "two-cut recording round-trips byte-identically")
	context.equal(decoded.player_count(), 3, "decoded two-cut recording keeps every roster slot")
	context.equal(decoded.frame_count(), TWO_CUT_FRAMES, "decoded two-cut recording keeps the exact final boundary")
	context.equal(decoded.skipped_frames(), 0, "decoded two-cut recording skips nothing")
	context.equal(decoded.checksum(TWO_CUT_FRAMES), terminal, "decoded terminal checksum matches the captured boundary")
	_callback_playback_two_cut(context, decoded, prefixes, expected)
	_expert_playback_two_cut(context, decoded, prefixes, expected)
	_two_cut_controls(context, decoded, prefixes)


func _slot_input(slot: int, frame: int) -> PackedByteArray:
	return PackedByteArray([slot * 16 + frame + 1])


func _state_checksum(bytes: PackedByteArray) -> PackedByteArray:
	var hash: HashingContext = HashingContext.new()
	hash.start(HashingContext.HASH_MD5)
	hash.update(bytes)
	return hash.finish()


func _callback_playback_two_cut(context: RefCounted, replay: Replay, prefixes: Array[PackedByteArray], expected: TwoCutGame) -> void:
	var playback: TwoCutGame = TwoCutGame.new()
	var player: Player = Player.new()
	context.equal(player.configure(replay, playback, TwoCutGame.SNAPSHOT_BYTES), Types.Code.OK, "configure two-cut callback playback")
	for frame: int in range(TWO_CUT_FRAMES):
		context.equal(player.step(), Types.Code.OK, "callback playback validates and applies frame %d" % frame)
		context.bytes_equal(playback.canonical_bytes(), prefixes[frame], frame + 1, "callback playback matches independent boundary")
		context.equal(player.checked_checksum_count(), frame + 1, "callback playback counts each pre-input checksum")
		context.state(frame + 1, playback.canonical_bytes())
	context.equal(player.is_complete(), false, "callback playback needs the terminal SAVE before completion")
	context.equal(player.is_final_state_validated(), false, "callback terminal boundary is unvalidated before its SAVE")
	context.equal(player.step(), Types.Code.OK, "callback playback validates the terminal boundary")
	context.equal(player.current_frame(), TWO_CUT_FRAMES, "callback terminal SAVE performs no extra advance")
	context.equal(player.is_complete(), true, "callback playback completes after the terminal SAVE")
	context.equal(player.is_final_state_validated(), true, "callback playback validates the captured terminal checksum")
	context.equal(player.checked_checksum_count(), TWO_CUT_FRAMES + 1, "callback playback counts every pre-input and terminal checksum")
	context.bytes_equal(playback.canonical_bytes(), expected.canonical_bytes(), TWO_CUT_FRAMES, "callback playback reproduces the final independent state")
	context.equal(player.step(), Types.Code.FRAME_EXHAUSTED, "completed callback playback consumes no extra input")
	context.equal(player.checked_checksum_count(), TWO_CUT_FRAMES + 1, "exhausted callback playback keeps its checksum count")


func _expert_playback_two_cut(context: RefCounted, replay: Replay, prefixes: Array[PackedByteArray], expected: TwoCutGame) -> void:
	var player: Player = Player.new()
	var game: TwoCutGame = TwoCutGame.new()
	context.equal(player.configure_expert(replay, TwoCutGame.SNAPSHOT_BYTES), Types.Code.OK, "configure two-cut expert playback")
	for frame: int in range(TWO_CUT_FRAMES):
		context.equal(_advance_expert(context, player, game), Types.Code.OK, "expert validates and applies frame %d" % frame)
		context.bytes_equal(game.canonical_bytes(), prefixes[frame], frame + 1, "expert playback matches independent boundary")
		context.equal(player.checked_checksum_count(), frame + 1, "expert playback counts each pre-input checksum")
		context.state(frame + 1, game.canonical_bytes())
	context.equal(player.is_complete(), false, "expert playback needs the terminal SAVE before completion")
	context.equal(player.is_final_state_validated(), false, "expert terminal boundary is unvalidated before its SAVE")
	context.equal(_advance_expert(context, player, game), Types.Code.OK, "expert validates the terminal boundary")
	context.equal(player.current_frame(), TWO_CUT_FRAMES, "expert terminal SAVE performs no extra advance")
	context.equal(player.is_complete(), true, "expert playback completes after the terminal SAVE")
	context.equal(player.is_final_state_validated(), true, "expert playback validates the captured terminal checksum")
	context.equal(player.checked_checksum_count(), TWO_CUT_FRAMES + 1, "expert playback counts every pre-input and terminal checksum")
	context.bytes_equal(game.canonical_bytes(), expected.canonical_bytes(), TWO_CUT_FRAMES, "expert playback reproduces the final independent state")
	context.equal(player.begin_advance().code, Types.Code.FRAME_EXHAUSTED, "completed expert playback consumes no extra input")
	context.equal(player.checked_checksum_count(), TWO_CUT_FRAMES + 1, "exhausted expert playback keeps its checksum count")


func _advance_expert(context: RefCounted, player: Player, game: TwoCutGame) -> int:
	var opened: Types.Result = player.begin_advance()
	if opened.code != Types.Code.READY:
		return opened.code
	while true:
		var request: Types.Request = opened.batch.next_request()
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
		context.equal(player.complete_request(request.batch_id, request.request_id, ok, checksum).code, Types.Code.OK, "expert request completes at its recorded boundary")
	return Types.Code.OK


func _two_cut_controls(context: RefCounted, decoded: Replay, prefixes: Array[PackedByteArray]) -> void:
	var one_input: Player = _corrupt_two_cut(context, decoded, prefixes, 1, TWO_CUT_ONE + 1, false, TWO_CUT_ONE + 1, "input_digest", "slot one tail input")
	context.equal(one_input.failure_frame() < TWO_CUT_TWO + 1, true, "slot one tail input corruption fails before slot two tail begins")
	var one_status: Player = _corrupt_two_cut(context, decoded, prefixes, 1, TWO_CUT_ONE + 1, true, TWO_CUT_ONE + 2, "state_checksum", "slot one tail status")
	context.equal(one_status.failure_frame() < TWO_CUT_TWO + 1, true, "slot one tail status corruption fails before slot two tail begins")
	_corrupt_two_cut(context, decoded, prefixes, 2, TWO_CUT_TWO + 1, false, TWO_CUT_TWO + 1, "input_digest", "slot two tail input")
	_corrupt_two_cut(context, decoded, prefixes, 2, TWO_CUT_TWO + 1, true, TWO_CUT_TWO + 2, "state_checksum", "slot two tail status")


func _corrupt_two_cut(
	context: RefCounted,
	decoded: Replay,
	prefixes: Array[PackedByteArray],
	slot: int,
	frame: int,
	change_status: bool,
	stop: int,
	comparison: String,
	label: String,
) -> Player:
	var changed: Replay = decoded.owned_copy()
	var players: int = changed.player_count()
	if change_status:
		changed._statuses[frame * players + slot] = Queue.Status.CONFIRMED
		var digest: PackedByteArray = changed.computed_input_digest(frame)
		for index: int in Replay.DIGEST_BYTES:
			changed._digests[frame * Replay.DIGEST_BYTES + index] = digest[index]
	else:
		changed._inputs[(frame * players + slot) * changed.input_width()] ^= 1
	var control: Replay = Replay.new()
	context.equal(control.decode(changed.to_bytes()), Replay.DecodeCode.OK, label + " serialized corruption decodes")
	var game: TwoCutGame = TwoCutGame.new()
	var player: Player = Player.new()
	context.equal(player.configure(control, game, TwoCutGame.SNAPSHOT_BYTES), Types.Code.OK, label + " playback configures")
	for _boundary: int in stop:
		context.equal(player.step(), Types.Code.OK, label + " matching boundaries advance")
	if change_status:
		context.equal(game.canonical_bytes() != prefixes[stop - 1], true, label + " status rewrite changes canonical state before checksum comparison")
	context.equal(player.step(), Types.Code.DESYNC, label + " playback stops with DESYNC")
	context.equal(player.failure_frame(), stop, label + " names the exact first affected boundary")
	context.equal(player.failure_comparison(), comparison, label + " names the " + comparison + " comparison")
	context.equal(player.is_complete(), false, label + " corrupted playback cannot complete")
	return player
