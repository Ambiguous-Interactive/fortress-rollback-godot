extends RefCounted

# Value: protects=users can watch downloaded online recordings safely; fails_when=controls drift, imports accept incompatible games or checksum failures continue;
# why_new=core replay tests have no example loading or playback controls; seam=none
const Scene = preload("res://examples/online/replay.tscn")
const Viewer = preload("res://examples/online/replay_viewer.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")


class InvalidSaveGame:
	extends RefCounted

	# Variant deliberately exercises a malformed application callback return.
	func save_state(_frame: int, _writer: RefCounted) -> Variant:
		return true


	func simulate_frame(_frame: int, _inputs: Types.FrameInputs) -> bool:
		return true


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"controls",
			"rejects_incompatible",
			"stops_at_divergence",
			"scene_controls",
			"navigation",
			"navigation_boundaries",
			"full_length_recording",
			"wide_recordings",
			"empty_terminal",
			"input_inspection",
			"dropped_file",
			"recording_metadata",
			"paused_validation",
			"frame_submit",
			"repeat_playback",
			"repeat_selection",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"repeat_selection":
			_repeat_selection(context)
		"repeat_playback":
			_repeat_playback(context)
		"frame_submit":
			_frame_submit(context)
		"paused_validation":
			_paused_validation(context)
		"recording_metadata":
			_recording_metadata(context)
		"dropped_file":
			_dropped_file(context)
		"input_inspection":
			_input_inspection(context)
		"empty_terminal":
			_empty_terminal(context)
		"full_length_recording":
			_full_length_recording(context)
		"wide_recordings":
			_wide_recordings(context)
		"navigation_boundaries":
			_navigation_boundaries(context)
		"navigation":
			_navigation(context)
		"scene_controls":
			_scene_controls(context)
		"controls":
			_controls(context)
		"rejects_incompatible":
			_rejects_incompatible(context)
		"stops_at_divergence":
			_stops_at_divergence(context)
	context.finish()


# Value: protects=paused inspection names the selected recorded controls and finalized status; fails_when=inputs are hidden, stale or corrupt;
# why_new=scene status tests cover state checksums only; seam=none
func _input_inspection(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.viewer.has_method("input_summary"), true, "viewer exposes recorded input inspection")
	if not node.viewer.has_method("input_summary"):
		node._exit_tree()
		node.free()
		return
	context.equal(node.viewer.input_summary(), "No recording loaded.", "empty viewer has no input")
	var names: PackedStringArray = PackedStringArray(
		[
			"Neutral",
			"Left",
			"Right",
			"Left+Right",
			"Up",
			"Left+Up",
			"Right+Up",
			"Left+Right+Up",
			"Down",
			"Left+Down",
			"Right+Down",
			"Left+Right+Down",
			"Up+Down",
			"Left+Up+Down",
			"Right+Up+Down",
			"Left+Right+Up+Down",
		]
	)
	for buttons: int in 16:
		for disconnected: bool in [false, true]:
			var replay: Replay = recording(3)
			replay._inputs[0] = buttons
			replay._statuses[0] = Queue.Status.DISCONNECTED if disconnected else Queue.Status.CONFIRMED
			var digest: PackedByteArray = replay.computed_input_digest(0)
			for index: int in Replay.DIGEST_BYTES:
				replay._digests[index] = digest[index]
			context.equal(node.viewer.open_bytes(replay.to_bytes()), true, "complete recorded input imports")
			var expected: String = "Next input at frame 0: P1 %s (%s) | P2 Left (confirmed)." % [names[buttons], "disconnected" if disconnected else "confirmed"]
			context.equal(node.viewer.input_summary(), expected, "inspection decodes every button mask and recorded player status")
			node._refresh()
			context.equal(node._status.text.contains(expected), true, "scene shows selected input without advancing or validating state")
			context.equal(node.viewer.checked_checksum_count(), 0, "reading input does not claim state validation")
	var replay: Replay = recording(3)
	context.equal(node.viewer.open_bytes(replay.to_bytes()), true, "navigation input fixture imports")
	node.viewer.step()
	context.equal(node.viewer.input_summary(), "Next input at frame 1: P1 Right (confirmed) | P2 Up (confirmed).", "stepping inspects the next unapplied row")
	node.viewer.seek(3)
	node.viewer.tick()
	context.equal(node.viewer.input_summary(), "No recorded input at final frame 3.", "final boundary does not reuse the last input")
	node.viewer.seek(0)
	node.viewer.tick()
	context.equal(node.viewer.input_summary(), "Next input at frame 0: P1 Right (confirmed) | P2 Left (confirmed).", "backward navigation restores the selected input")
	for fault: String in ["input", "digest"]:
		var corrupt: Replay = recording(3)
		if fault == "input":
			corrupt._inputs[0] ^= 1
		else:
			corrupt._digests[0] ^= 1
		context.equal(node.viewer.open_bytes(corrupt.to_bytes()), true, "input corruption remains a playback comparison")
		context.equal(node.viewer.input_summary(), "Recorded input at frame 0 is unavailable: input digest mismatch.", "unverified corrupt values are never displayed as controls")
		context.equal(node.viewer.has_failure(), false, "inspection alone does not change playback lifetime")
		node.viewer.step()
		context.equal(node.viewer.has_failure(), true, "playback independently refuses corrupt input")
	context.state(node.viewer.current_frame(), node.viewer.game.canonical_bytes())
	node._exit_tree()
	node.free()


# Value: protects=initial-state-only downloads reopen and validate; fails_when=zero rows imply no file;
# why_new=viewer fixtures previously required positive frame counts; seam=none
func _empty_terminal(context: RefCounted) -> void:
	var initial: Simulation = Simulation.new()
	for changed: bool in [false, true]:
		var replay: Replay = recording(0)
		var node: Node2D = Scene.instantiate()
		node._ready()
		context.equal(node.viewer.open_bytes(replay.to_bytes()), false, "ordinary empty history remains unavailable")
		replay._format_version = Replay.TERMINAL_VERSION
		replay._terminal_checksum = Simulation.checksum(initial.canonical_bytes())
		if changed:
			replay._terminal_checksum[0] ^= 1
		var opened: bool = node.viewer.open_bytes(replay.to_bytes())
		context.equal(opened, true, "terminal checksum makes the initial state a complete recording")
		if not opened:
			node._exit_tree()
			node.free()
			continue
		node._refresh()
		context.equal(node._step_button.disabled, false, "initial checksum can be checked without an input")
		context.equal(node._restart_button.disabled, false, "a valid zero-input recording can restart")
		context.equal(node.viewer.recorded_checksum_count(), 1, "initial boundary has one recorded checksum")
		context.equal(node.viewer.checked_checksum_count(), 0, "opening alone claims no validation")
		node._step_button.pressed.emit()
		context.equal(node.viewer.current_frame(), 0, "validation adds no simulated frame")
		context.equal(node.viewer.has_failure(), changed, "initial mismatch fails rather than reporting completion")
		context.equal(node.viewer.checked_checksum_count(), 0 if changed else 1, "only a matching initial checksum is counted")
		context.bytes_equal(node.viewer.game.canonical_bytes(), initial.canonical_bytes(), 0, "empty replay keeps the initial state")
		if changed:
			var failure: Dictionary = JSON.parse_string(node.viewer.failure_report_bytes().get_string_from_utf8())
			context.equal(failure.failure.frame, 0, "initial mismatch identifies boundary zero")
			context.equal(failure.failure.expected, replay.checksum(0).hex_encode(), "failure keeps expected initial checksum")
			context.equal(failure.failure.actual, Simulation.checksum(initial.canonical_bytes()).hex_encode(), "failure keeps actual initial checksum")
		else:
			context.equal(node.viewer.message.contains("Replay complete"), true, "matching initial validation completes")
			context.equal(node.viewer.message.contains("including the final state"), true, "zero-input completion identifies verified initial/final boundary")
			node._restart_button.pressed.emit()
			context.equal(node.viewer.checked_checksum_count(), 0, "restart clears previous validation coverage")
			node._step_button.pressed.emit()
			context.equal(node.viewer.checked_checksum_count(), 1, "restarted initial validation succeeds")
		node._exit_tree()
		node.free()


# Value: protects=ten-minute online downloads reopen through the native viewer; fails_when=the file cap is below valid output size;
# why_new=existing imports contain at most 300 frames; seam=none
func _full_length_recording(context: RefCounted) -> void:
	var replay: Replay = recording(Viewer.MAX_FRAMES, 8)
	replay._text[0] = "x".repeat(Replay.MAX_TEXT_BYTES)
	var bytes: PackedByteArray = replay.to_bytes()
	context.equal(bytes.size() > 1333000, true, "full eight-seat recording exceeds the former two-seat cap")
	var process: int = 0 if OS.has_feature("web") else OS.get_process_id()
	var path: String = "user://test-full-length-replay-%d.frrp" % process
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	context.equal(file != null, true, "open process-owned replay import fixture")
	if file == null:
		return
	file.store_buffer(bytes)
	context.equal(file.get_error(), OK, "write complete replay import fixture")
	file.close()
	var node: Node2D = Scene.instantiate()
	node._ready()
	node._native_file(path)
	context.equal(node.viewer.frame_count(), Viewer.MAX_FRAMES, "native file chooser accepts all ten recorded minutes")
	context.equal(node.viewer.recorded_checksum_count(), Viewer.MAX_FRAMES, "full-length import preserves every recorded checksum")
	context.equal(node.viewer.input_change_target(true), 1, "full-rate maximum-length input changes remain navigable")
	node.viewer.step()
	context.equal(node.viewer.current_frame(), 1, "full-length recording starts normal validated playback")
	bytes.resize(Viewer.MAX_BYTES + 1)
	file = FileAccess.open(path, FileAccess.WRITE)
	context.equal(file != null, true, "open oversized replay import fixture")
	if file != null:
		file.store_buffer(bytes)
		context.equal(file.get_error(), OK, "write oversized replay import fixture")
		file.close()
		node._files_dropped(PackedStringArray([path]))
		context.equal(node.viewer.message, Viewer.FILE_SIZE_MESSAGE, "native file chooser rejects one byte beyond the bound")
		context.equal(node.viewer.current_frame(), 1, "refused oversized import preserves existing playback")
	context.state(node.viewer.current_frame(), node.viewer.game.canonical_bytes())
	node._exit_tree()
	node.free()
	context.equal(DirAccess.remove_absolute(ProjectSettings.globalize_path(path)), OK, "remove process-owned replay fixture")


# Value: protects=wide recordings render and verify every original seat; fails_when=the viewer assumes two players; seam=production import and player
func _wide_recordings(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	for seats: int in range(8, 1, -1):
		var replay: Replay = recording(24, seats)
		var accepted: bool = node.viewer.open_bytes(replay.to_bytes())
		context.equal(accepted, true, "import %d-player recording" % seats)
		if not accepted:
			continue
		node._refresh()
		context.equal(node._change_player.item_count, seats + 1, "one input filter per recorded seat")
		context.equal(node.viewer.change_player(), -1, "selection outside the new roster resets to all")
		context.equal(node._change_player.get_item_text(seats), "Player %d" % seats, "last seat is selectable")
		node._change_player.item_selected.emit(seats)
		context.equal(node.viewer.change_player(), seats - 1, "scene selects the highest recorded slot")
		context.equal(node.viewer.input_change_target(true), 1, "highest recorded slot has its own input changes")
		context.equal(node.viewer.status_change_target(true), seats + 3 if seats > 2 else -1, "status navigation follows the selected seat")
		var expected: Simulation = Simulation.new(seats)
		for frame: int in replay.frame_count():
			context.equal(expected.simulate_frame(frame, replay.inputs(frame)), true, "independent game consumes original row")
			node.viewer.step()
		context.equal(node.viewer.checked_checksum_count(), 24, "all available checksums validate")
		context.bytes_equal(node.viewer.game.canonical_bytes(), expected.canonical_bytes(), 24, "wide playback reproduces every seat")
	node._exit_tree()
	node.free()


static func recording(frames: int = 24, players: int = 2) -> Replay:
	var config: Config = Config.new()
	config.player_count = players
	config.diagnostic_version = Viewer.GAME_VERSION
	config.diagnostic_seed = "1701"
	var replay: Replay = Replay.new()
	replay._start(config)
	var game: Simulation = Simulation.new(players)
	for frame: int in range(frames):
		var row: PackedByteArray = PackedByteArray([2 if frame < 12 else 8, 1 if frame % 2 == 0 else 4])
		var statuses: PackedByteArray = PackedByteArray()
		statuses.resize(players)
		statuses.fill(Queue.Status.CONFIRMED)
		for slot: int in range(2, players):
			var disconnect_at: int = 4 + slot
			row.append((slot + mini(frame, disconnect_at - 1)) % 16)
			if frame >= disconnect_at:
				statuses[slot] = Queue.Status.DISCONNECTED
		replay._append(row, Simulation.checksum(game.canonical_bytes()), false, statuses)
		game.simulate_frame(frame, replay.inputs(frame))
	return replay


func _controls(context: RefCounted) -> void:
	var viewer: Viewer = Viewer.new()
	viewer.step()
	viewer.toggle_play()
	context.equal(viewer.is_playing, false, "empty player stays paused")
	var replay: Replay = recording()
	context.equal(viewer.open_bytes(replay.to_bytes()), true, "opens online replay")
	context.equal(viewer.frame_count(), 24, "knows recorded length")
	viewer.tick()
	context.equal(viewer.current_frame(), 0, "opens paused")
	viewer.step()
	context.equal(viewer.current_frame(), 1, "single step")
	viewer.toggle_play()
	viewer.tick()
	viewer.toggle_play()
	viewer.tick()
	context.equal(viewer.current_frame(), 2, "play then pause")
	viewer.restart()
	context.equal([viewer.current_frame(), viewer.game.frame, viewer.is_playing], [0, 0, false], "restart resets both game and controls")
	var expected: Simulation = Simulation.new()
	viewer.toggle_play()
	for frame: int in range(24):
		viewer.tick()
		expected.simulate_frame(frame, replay.inputs(frame))
		context.bytes_equal(viewer.game.canonical_bytes(), expected.canonical_bytes(), frame, "same recorded canonical state")
	context.equal(viewer.is_playing, false, "completion pauses")
	context.equal(viewer.message.contains("Replay complete"), true, "completion visible")
	viewer.toggle_play()
	viewer.tick()
	context.equal(viewer.current_frame(), 24, "completed playback does not advance")
	context.state(24, viewer.game.canonical_bytes())


func _rejects_incompatible(context: RefCounted) -> void:
	var viewer: Viewer = Viewer.new()
	var original: Replay = recording()
	original._text[2] = "fortress-rollback f13cd5c0f2815926785a395947e18da0dbea0dd8"
	context.equal(viewer.open_bytes(original.to_bytes()), true, "dependency refresh preserves original-baseline recordings")
	context.equal(viewer.open_bytes(recording().to_bytes()), true, "healthy control")
	viewer.step()
	viewer.toggle_play()
	var expected: PackedByteArray = viewer.game.canonical_bytes()
	for field: int in range(5):
		var replay: Replay = recording()
		match field:
			0:
				replay._text[4] = "unknown-game"
			1:
				replay._text[3] = "9223372036854775808"
			2:
				replay._text[1] = "incompatible-addon"
			3:
				replay._text[2] = "unknown-upstream"
			4:
				replay._inputs[0] = 255
		context.equal(viewer.open_bytes(replay.to_bytes()), false, "rejects incompatible field %d" % field)
		context.equal(viewer.current_frame(), 1, "failed import retains position")
		context.equal(viewer.is_playing, true, "failed import preserves play state")
		context.bytes_equal(viewer.game.canonical_bytes(), expected, 1, "failed import keeps state")
	var empty: Replay = recording(0)
	context.equal(viewer.open_bytes(empty.to_bytes()), false, "rejects empty file")
	var skipped: Replay = recording()
	skipped._flags[0] = Replay.FLAG_SKIPPED
	skipped._inputs[0] = 0
	skipped._inputs[1] = 0
	skipped._skipped = 1
	context.equal(viewer.open_bytes(skipped.to_bytes()), false, "rejects missing recorded inputs")
	context.equal(viewer.open_bytes(PackedByteArray([0, 1, 2])), false, "rejects malformed file")
	context.equal(viewer.message.begins_with("Could not open replay"), true, "names the malformed reason")
	var older: PackedByteArray = recording().to_bytes()
	older.encode_u16(4, 2)
	context.equal(viewer.open_bytes(older), false, "rejects an older format version")
	context.equal(viewer.message.contains("another format version"), true, "names the version reason")
	var oversized: PackedByteArray = PackedByteArray()
	oversized.resize(Viewer.MAX_BYTES + 1)
	context.equal(viewer.open_bytes(oversized), false, "bounds file bytes")
	context.state(viewer.current_frame(), viewer.game.canonical_bytes())


func _stops_at_divergence(context: RefCounted) -> void:
	var replay: Replay = recording()
	replay._inputs[2 * 7] = 1
	var viewer: Viewer = Viewer.new()
	context.equal(viewer.open_bytes(replay.to_bytes()), true, "shape-correct corrupt replay loads")
	viewer.toggle_play()
	for _tick: int in range(30):
		viewer.tick()
	context.equal(viewer.current_frame(), 7, "stops at the frame that owns the corrupted input")
	context.equal(viewer.is_playing, false, "divergence pauses")
	context.equal(viewer.message.contains("stopped at frame 7"), true, "identifies the frame with the corrupted input")
	var bytes: PackedByteArray = viewer.game.canonical_bytes()
	viewer.step()
	viewer.toggle_play()
	viewer.tick()
	context.bytes_equal(viewer.game.canonical_bytes(), bytes, 7, "failed replay remains stopped")
	viewer.restart()
	context.equal(viewer.current_frame(), 0, "can restart after failure")
	context.state(7, bytes)


static func _button(node: Node, caption: String) -> Button:
	for child: Node in node.find_children("*", "Button", true, false):
		if child is Button and child.text == caption:
			return child
	return null


func _scene_controls(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.viewer.open_bytes(recording().to_bytes()), true, "open recording for real controls")
	node._refresh()
	_button(node, "Play").pressed.emit()
	context.equal(node.viewer.is_playing, true, "Play starts playback")
	_button(node, "Step").pressed.emit()
	context.equal(node.viewer.current_frame(), 1, "Step advances exactly one frame while playing")
	context.equal(node.viewer.is_playing, false, "Step pauses playback")
	context.equal(node.viewer.message, "Paused.", "Step updates paused status")
	var has_paused_label: bool = false
	for label: Node in node.find_children("*", "Label", true, false):
		if label is Label and label.text.begins_with("Paused.\nFrame 1 /"):
			has_paused_label = true
	context.equal(has_paused_label, true, "visible status agrees with paused playback")
	var recording_with_mismatch: Replay = recording()
	recording_with_mismatch._inputs[2 * 7] = 1
	context.equal(node.viewer.open_bytes(recording_with_mismatch.to_bytes()), true, "open recording with checksum disagreement")
	node._refresh()
	_button(node, "Play").pressed.emit()
	for tick: int in range(30):
		node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 7, "real scene stops at the frame with the corrupted input")
	context.equal(_button(node, "Play").disabled, true, "failed playback disables Play")
	context.equal(_button(node, "Step").disabled, true, "failed playback disables Step")
	context.equal(_button(node, "Restart").disabled, false, "failed playback permits restart")
	_button(node, "Restart").pressed.emit()
	context.equal(_button(node, "Play").disabled, false, "restart enables playback")
	context.equal(_button(node, "Step").disabled, false, "restart enables single stepping")
	context.equal(node.viewer.open_bytes(recording(1).to_bytes()), true, "single-frame boundary")
	node._refresh()
	_button(node, "Play").pressed.emit()
	_button(node, "Step").pressed.emit()
	context.equal(node.viewer.message.begins_with("Replay complete."), true, "completion overrides paused notice")
	context.equal(_button(node, "Play").disabled, true, "completed playback disables Play")
	context.equal(_button(node, "Step").disabled, true, "completed playback disables Step")
	context.state(node.viewer.current_frame(), node.viewer.game.canonical_bytes())
	node._exit_tree()
	node.free()


func _navigation(context: RefCounted) -> void:
	_time_navigation(context)
	var viewer: Viewer = Viewer.new()
	context.equal(viewer.has_method("seek"), true, "frame navigation is available")
	if not viewer.has_method("seek"):
		return
	var replay: Replay = recording(300)
	context.equal(viewer.open_bytes(replay.to_bytes()), true, "open long recording")
	context.equal(viewer.call("seek", 299), true, "request distant frame")
	context.equal(viewer.current_frame(), 0, "seek starts without blocking")
	viewer.tick()
	context.equal(viewer.current_frame(), 120, "one tick has a bounded replay budget")
	context.equal(viewer.call("is_seeking"), true, "long seek continues later")
	viewer.call("cancel_seek")
	viewer.tick()
	context.equal(viewer.current_frame(), 120, "cancel pauses at a validated boundary")
	context.equal(viewer.call("seek", 30), true, "backward seek restarts sequential validation")
	viewer.tick()
	var expected: Simulation = Simulation.new()
	for frame: int in 30:
		expected.simulate_frame(frame, replay.inputs(frame))
	context.bytes_equal(viewer.game.canonical_bytes(), expected.canonical_bytes(), 30, "backward navigation canonical equality")
	context.equal(viewer.call("is_seeking"), false, "seek reaches exact target")
	context.equal(viewer.is_playing, false, "navigation finishes paused")
	for invalid: int in [-1, 301, 9223372036854775807]:
		context.equal(viewer.call("seek", invalid), false, "reject invalid target")
		context.equal(viewer.current_frame(), 30, "invalid target preserves frame")
	context.equal(viewer.call("seek", 300), true, "can navigate to final boundary")
	while viewer.call("is_seeking"):
		viewer.tick()
	context.equal(viewer.current_frame(), 300, "seek completes recording")
	context.equal(viewer.call("seek", 0), true, "return to initial boundary")
	context.equal(viewer.current_frame(), 0, "zero target resets immediately")
	replay._inputs[14] = 1
	context.equal(viewer.open_bytes(replay.to_bytes()), true, "load shape-correct corruption")
	viewer.call("seek", 300)
	viewer.tick()
	context.equal(viewer.current_frame(), 7, "seek cannot skip the corrupted input")
	context.equal(viewer.call("is_seeking"), false, "failure cancels seek")
	context.equal(viewer.can_step(), false, "failure remains terminal")
	context.equal(viewer.message.contains("stopped at frame 7"), true, "failure visible during navigation")
	context.state(7, viewer.game.canonical_bytes())
	var node: Node2D = Scene.instantiate()
	node._ready()
	node.viewer.open_bytes(recording(300).to_bytes())
	node._refresh()
	var target: SpinBox = node.find_children("*", "SpinBox", true, false)[0]
	target.get_line_edit().text = "299"
	_button(node, "Go").pressed.emit()
	context.equal(node.viewer.is_seeking(), true, "Go applies typed target")
	context.equal(_button(node, "Cancel seek").disabled, false, "seek exposes cancel")
	context.equal(_button(node, "Play").disabled, true, "seek disables playback controls")
	node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 120, "scene seek budget enforced")
	_button(node, "Cancel seek").pressed.emit()
	node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 120, "real cancel pauses")
	context.equal(_button(node, "Play").disabled, false, "cancel permits playback")
	context.equal(node.viewer.message, "Paused.", "cancel updates visible message")
	node._exit_tree()
	node.free()


func _navigation_boundaries(context: RefCounted) -> void:
	for boundary: int in [0, 8, 120]:
		var replay: Replay = recording(300)
		if boundary == 0:
			replay._checksums[0] ^= 1
		else:
			replay._inputs[2 * (boundary - 1)] = 1
		var viewer: Viewer = Viewer.new()
		context.equal(viewer.open_bytes(replay.to_bytes()), true, "shape-correct corruption loads")
		viewer.seek(299 if boundary == 120 else boundary)
		viewer.tick()
		if boundary == 120:
			viewer.cancel_seek()
		# A corrupted input row is refused by the frame that owns it, one frame before the
		# boundary whose checksum used to report it.
		var failure: int = 0 if boundary == 0 else boundary - 1
		context.equal(viewer.current_frame(), failure, "navigation stops at the frame that owns the failure")
		context.equal(viewer.can_step(), false, "selected saved boundary must match")
		context.equal(viewer.message.contains("stopped at frame %d" % failure), true, "boundary mismatch visible")
		context.equal([viewer.is_playing, viewer.is_seeking()], [false, false], "boundary failure stops all work")
		var message: String = viewer.message
		viewer.cancel_seek()
		context.equal(viewer.message, message, "cancel cannot erase failure")
		context.equal(viewer.seek(-1), false, "invalid seek rejected after failure")
		context.equal(viewer.open_bytes(PackedByteArray([0])), false, "invalid import rejected after failure")
		context.equal(viewer.can_step(), false, "invalid operations preserve failure latch")
		viewer.restart()
		context.equal(viewer.can_step(), true, "restart clears navigation failure latch")
		if boundary > 0:
			viewer.seek(0)
			context.equal(viewer.can_step(), true, "earlier healthy boundary remains inspectable")
	var viewer: Viewer = Viewer.new()
	viewer.open_bytes(recording(1).to_bytes())
	viewer.seek(1)
	viewer.tick()
	viewer.seek(1)
	context.equal(viewer.message.begins_with("Replay complete."), true, "same final target preserves completion")


# Value: protects=file imports preserve bounded validation and active control ownership; fails_when=drop or browser completion replaces busy playback;
# why_new=viewer byte imports do not cover file event completion during dragging; seam=real files and scene callbacks
func _dropped_file(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.has_method("_files_dropped"), true, "viewer accepts dropped files")
	if not node.has_method("_files_dropped"):
		node.free()
		return
	var process: int = 0 if OS.has_feature("web") else OS.get_process_id()
	var path: String = "user://test-dropped-replay-%d.frrp" % process
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(recording(8).to_bytes())
	file.close()
	node._files_dropped(PackedStringArray([path]))
	context.equal(node.viewer.frame_count(), 8, "drop opens identified recording")
	node.viewer.step()
	var original: PackedByteArray = node.viewer.game.canonical_bytes()
	for paths: PackedStringArray in [PackedStringArray(), PackedStringArray([path, path]), PackedStringArray([path + ".missing"])]:
		node._files_dropped(paths)
		context.equal(node.viewer.current_frame(), 1, "rejected drop preserves selected frame")
		context.bytes_equal(node.viewer.game.canonical_bytes(), original, 1, "rejected drop preserves canonical state")
	file = FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(PackedByteArray([0, 1, 2]))
	file.close()
	node._files_dropped(PackedStringArray([path]))
	context.equal(node.viewer.current_frame(), 1, "malformed dropped recording preserves playback")
	context.equal(node.viewer.message.contains("malformed"), true, "drop uses decoder's failure explanation")
	node._is_scrubbing = true
	var message: String = node.viewer.message
	node._files_dropped(PackedStringArray([path + ".missing"]))
	context.equal(node.viewer.message, message, "active scrub preserves controls and message")
	var replacement: String = Marshalls.raw_to_base64(recording(12).to_bytes())
	for completion: Array in [[replacement, ""], ["", "Could not read the replay file."]]:
		node._web_file(completion)
		context.equal(node.viewer.frame_count(), 8, "browser completion cannot replace a dragged recording")
		context.equal(node.viewer.current_frame(), 1, "browser completion preserves dragged frame")
		context.equal(node.viewer.message, message, "browser completion preserves active drag feedback")
		context.bytes_equal(node.viewer.game.canonical_bytes(), original, 1, "browser completion preserves dragged state")
	node._is_scrubbing = false
	var pending: RefCounted = node.viewer._player.begin_advance()
	context.equal(pending.code, Types.Code.READY, "manual request owns playback")
	node._files_dropped(PackedStringArray([path + ".missing"]))
	context.equal(node.viewer.message, message, "active game work preserves message")
	for completion: Array in [[replacement, ""], ["", "Could not read the replay file."]]:
		node._web_file(completion)
		context.equal(node.viewer.message, message, "browser completion preserves active game feedback")
		context.equal(node.viewer.current_frame(), 1, "browser completion preserves active game frame")
	node.viewer._player.terminate()
	node._web_file([replacement, ""])
	context.equal(node.viewer.frame_count(), 12, "idle browser completion still imports a valid recording")
	node._exit_tree()
	node.free()
	context.equal(DirAccess.remove_absolute(ProjectSettings.globalize_path(path)), OK, "remove owned drop fixture")


# Value: protects=healthy replay inspection identifies the selected file without markup or unbounded layout;
# fails_when=metadata stays stale after replacement or inflates the scene; why_new=failure reports expose provenance only after errors; seam=none
func _recording_metadata(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.viewer.has_method("recording_details"), true, "healthy viewer exposes recording provenance")
	if not node.viewer.has_method("recording_details"):
		node._exit_tree()
		node.free()
		return
	context.equal(node.viewer.recording_details(), "No recording loaded.", "empty viewer has no retained provenance")
	for engine: String in ["4.3.stable.recorded", "[b]" + "x".repeat(Replay.MAX_TEXT_BYTES - 7) + "[/b]"]:
		var replay: Replay = recording(8)
		replay._text[0] = engine
		var bytes: PackedByteArray = replay.to_bytes()
		context.equal(node.viewer.open_bytes(bytes), true, "printable engine metadata imports")
		node._refresh()
		var details: String = node.viewer.recording_details()
		context.equal(details.contains("Recorded engine: " + JSON.stringify(engine)), true, "recorded engine is quoted verbatim")
		context.equal(details.contains("Playback engine: " + JSON.stringify(Engine.get_version_info().string)), true, "current engine remains separate from recorded metadata")
		for item: String in [replay.addon_version(), replay.upstream_revision(), replay.game_seed(), replay.game_version()]:
			context.equal(details.contains(JSON.stringify(item)), true, "details retain each format metadata field")
		var hash: HashingContext = HashingContext.new()
		hash.start(HashingContext.HASH_SHA256)
		hash.update(bytes)
		context.equal(details.contains(hash.finish().hex_encode()), true, "details identify the exact selected file")
		context.equal(details.contains("File bytes: %d" % bytes.size()), true, "details retain received file size")
		context.equal(details.length() <= 2048, true, "bounded metadata keeps the tooltip finite")
		var label: Label = node.find_child("RecordingMetadata", true, false) as Label
		context.equal(label != null, true, "scene presents provenance in a plain label")
		if label != null:
			context.equal(label.clip_text, true, "long file metadata cannot widen its row")
			context.equal(label.text_overrun_behavior, TextServer.OVERRUN_TRIM_ELLIPSIS, "long metadata remains visibly truncated")
			context.equal(label.tooltip_text, details, "tooltip exposes complete literal metadata")
			context.equal(label.mouse_filter, Control.MOUSE_FILTER_PASS, "actual hover can reach recording metadata")
			context.equal(label.has_method("_make_custom_tooltip"), true, "metadata hover provides bounded wrapping")
			if label.has_method("_make_custom_tooltip"):
				var tooltip: Label = label.call("_make_custom_tooltip", details) as Label
				context.equal(tooltip != null, true, "tooltip remains plain text")
				if tooltip != null:
					context.equal(tooltip.text, details, "wrapped tooltip preserves every metadata character")
					context.equal(tooltip.autowrap_mode, TextServer.AUTOWRAP_WORD_SMART, "long unbroken metadata can wrap")
					context.equal(tooltip.custom_minimum_size.x <= 560, true, "tooltip width is bounded")
					tooltip.free()
			context.equal(label.text, node.viewer.recording_summary(), "visible summary follows selected file")
		context.equal(node.viewer.checked_checksum_count(), 0, "provenance display does not validate recorded states")
		node.viewer.step()
		context.equal(node.viewer.open_bytes(PackedByteArray([0])), false, "malformed replacement refuses")
		context.equal(node.viewer.recording_details(), details, "refused import preserves original file identity")
		node.viewer.restart()
		context.equal(node.viewer.recording_details(), details, "restart preserves selected file identity")
		node.viewer.terminate()
		context.equal(node.viewer.recording_details(), details, "stopped playback still identifies the selected recording")
	context.state(node.viewer.current_frame(), node.viewer.game.canonical_bytes())
	node._exit_tree()
	node.free()


# Value: protects=users can validate the displayed initial or paused state without advancing input;
# fails_when=validation consumes input, accepts divergence or runs during held navigation; why_new=step and seek require navigation; seam=none
func _paused_validation(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	var button: Button = _button(node, "Validate state")
	context.equal(button != null, true, "scene exposes explicit paused state validation")
	if button == null:
		node._exit_tree()
		node.free()
		return
	context.equal(button.disabled, true, "empty viewer cannot validate")
	for recorded: bool in [false, true]:
		var replay: Replay = recording(310)
		if not recorded:
			replay._flags.fill(0)
		context.equal(node.viewer.open_bytes(replay.to_bytes()), true, "paused validation fixture imports")
		node._refresh()
		context.equal(button.disabled, false, "initial state can be inspected without stepping")
		var original: PackedByteArray = node.viewer.game.canonical_bytes()
		button.pressed.emit()
		context.equal(node.viewer.current_frame(), 0, "validation consumes no input")
		context.bytes_equal(node.viewer.game.canonical_bytes(), original, 0, "validation preserves displayed state")
		context.equal(node.viewer.checked_checksum_count(), 1 if recorded else 0, "only existing recorded state evidence counts")
		context.equal(node.viewer.current_state_coverage_message().contains("recorded checksum matched"), recorded, "state coverage distinguishes absent recorded evidence")
		button.pressed.emit()
		context.equal(node.viewer.checked_checksum_count(), 1 if recorded else 0, "revalidation does not inflate distinct coverage")
		node.viewer.toggle_play()
		node._refresh()
		context.equal(button.disabled, true, "playing state disables paused validation")
		var message: String = node.viewer.message
		node._validate_state()
		context.equal(node.viewer.is_playing, true, "forced action during playback preserves cadence")
		context.equal(node.viewer.message, message, "refused action preserves playback message")
		node.viewer.toggle_play()
		var work: Types.Result = node.viewer._player.begin_validate_current_frame()
		context.equal(work.code, Types.Code.READY, "paused expert SAVE owns the displayed boundary")
		var request: Types.Request = work.batch.next_request()
		node._refresh()
		context.equal(button.disabled, true, "idle manual batch disables paused validation")
		context.equal(node.viewer.validate_state(), false, "controller refuses manual-owned validation")
		context.equal(request.writer.status(), request.writer.Code.OK, "refusal preserves the manual writer")
		node.viewer._player.terminate()
		node.viewer.restart()
		node._is_scrubbing = true
		node._refresh()
		context.equal(button.disabled, true, "held timeline disables validation")
		node._validate_state()
		context.equal(node.viewer.current_frame(), 0, "held timeline preserves selected frame")
		node._is_scrubbing = false
		node.viewer.seek(310)
		node._refresh()
		context.equal(button.disabled, true, "active seek disables validation")
		node.viewer.cancel_seek()
		node.viewer.restart()
	var replay: Replay = recording(3)
	var final_game: Simulation = Simulation.new()
	for frame: int in replay.frame_count():
		final_game.simulate_frame(frame, replay.inputs(frame))
	replay._format_version = Replay.TERMINAL_VERSION
	replay._terminal_checksum = Simulation.checksum(final_game.canonical_bytes())
	node.viewer.open_bytes(replay.to_bytes())
	for frame: int in replay.frame_count():
		node.viewer._player.step()
	context.equal(node.viewer._player.is_final_state_validated(), false, "direct input playback leaves terminal state unchecked")
	node._refresh()
	context.equal(button.disabled, false, "paused terminal state can be checked without another input")
	button.pressed.emit()
	context.equal(node.viewer.current_frame(), 3, "terminal validation consumes no nonexistent input")
	context.equal(node.viewer._player.is_final_state_validated(), true, "terminal action checks recorded ending")
	node.viewer.open_bytes(replay.to_bytes())
	node.viewer.game.x[0] += 1
	node._refresh()
	button.pressed.emit()
	context.equal(node.viewer.has_failure(), true, "explicit validation catches initial-state divergence")
	context.equal(node.viewer.current_frame(), 0, "failure identifies the unapplied initial boundary")
	context.equal(node.viewer._player.failure_comparison(), "state_checksum", "failure retains exact comparison")
	context.equal(node.viewer.failure_report_bytes().is_empty(), false, "explicit validation failure exposes downloadable evidence")
	context.equal(button.disabled, true, "failed playback disables validation until restart")
	node.viewer.restart()
	node.viewer._player._game = InvalidSaveGame.new()
	context.equal(node.viewer.validate_state(), false, "malformed callback is refused through explicit validation")
	context.equal(node.viewer._player.failure_code(), Types.Code.CALLBACK_FAILED, "malformed result retains callback failure")
	context.equal(node.viewer._is_busy(), false, "malformed result releases the game guard")
	context.equal(node.viewer.current_frame(), 0, "malformed result consumes no input")
	node._exit_tree()
	node.free()


# Value: protects=coarse replay navigation checks every input and preserves held controls; fails_when=jumps skip validation or override ownership;
# why_new=frame navigation tests exercise typed destinations only; seam=none
func _time_navigation(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	var forward: Button = _button(node, "Forward 5 seconds")
	context.equal(forward != null, true, "five-second navigation is available")
	if forward == null:
		node._exit_tree()
		node.free()
		return
	context.equal(forward.disabled, true, "empty viewer disables jumps")
	var replay: Replay = recording(650)
	node.viewer.open_bytes(replay.to_bytes())
	node._refresh()
	context.equal(_button(node, "Start").disabled, true, "initial boundary disables Start")
	for target: int in [300, 600, 650]:
		forward.pressed.emit()
		context.equal(node.viewer.is_playing, false, "jump pauses playback")
		var previous: int = node.viewer.current_frame()
		while node.viewer.is_seeking():
			node._physics_process(0.0)
			context.equal(node.viewer.current_frame() - previous <= Viewer.SEEK_FRAMES_PER_TICK, true, "time jumps retain bounded service")
			previous = node.viewer.current_frame()
		var expected: Simulation = Simulation.new()
		for frame: int in target:
			expected.simulate_frame(frame, replay.inputs(frame))
		context.equal(node.viewer.current_frame(), target, "jump clamps to recorded ending")
		context.bytes_equal(node.viewer.game.canonical_bytes(), expected.canonical_bytes(), target, "jump reproduces original canonical prefix")
	context.equal(forward.disabled, true, "final boundary disables forward jumps")
	_button(node, "Back 5 seconds").pressed.emit()
	while node.viewer.is_seeking():
		node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 350, "backward jump is relative to displayed state")
	node._timeline_drag_started()
	for caption: String in ["Start", "End", "Back 5 seconds", "Forward 5 seconds"]:
		context.equal(_button(node, caption).disabled, true, "timeline hold disables time navigation")
		_button(node, caption).pressed.emit()
	context.equal(node.viewer.current_frame(), 350, "direct signals preserve timeline hold")
	node._timeline_drag_ended(false)
	_button(node, "Start").pressed.emit()
	context.equal(node.viewer.current_frame(), 0, "Start returns to initial state")
	var right: InputEventKey = InputEventKey.new()
	right.keycode = KEY_L
	right.pressed = true
	for modifier: String in ["ctrl_pressed", "alt_pressed", "meta_pressed", "shift_pressed", "echo"]:
		right.set(modifier, true)
		node._unhandled_key_input(right)
		context.equal(node.viewer.is_seeking(), false, "modified and repeated jump shortcuts preserve playback")
		right.set(modifier, false)
	node._unhandled_key_input(right)
	while node.viewer.is_seeking():
		node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 300, "L shortcut uses verified five-second navigation")
	replay._inputs[2 * 7] ^= 1
	node.viewer.open_bytes(replay.to_bytes())
	node._refresh()
	_button(node, "End").pressed.emit()
	while node.viewer.is_seeking():
		node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 7, "End cannot bypass corrupt input")
	context.equal(node.viewer.has_failure(), true, "jump exposes owning validation failure")
	context.state(7, node.viewer.game.canonical_bytes())
	node._exit_tree()
	node.free()


# Value: protects=typed frame selection commits on Enter with normal verified navigation;
# fails_when=Enter only edits a number or bypasses ownership; why_new=Go button tests omit submission; seam=none
func _frame_submit(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.viewer.open_bytes(recording(400).to_bytes()), true, "load typed navigation recording")
	node._refresh()
	var editor: LineEdit = node._target.get_line_edit()
	editor.text = "301"
	editor.text_submitted.emit(editor.text)
	context.equal(node.viewer.is_seeking(), true, "Enter starts bounded navigation")
	context.equal(node.viewer.current_frame(), 0, "Enter does not synchronously simulate a long prefix")
	for tick: int in range(4):
		node._physics_process(0.0)
	context.equal(node.viewer.current_frame(), 301, "typed target commits exact frame")
	context.equal(node.viewer.is_playing, false, "typed navigation ends paused")
	var expected: Viewer = Viewer.new()
	expected.open_bytes(recording(400).to_bytes())
	for frame: int in range(301):
		expected.step()
	context.bytes_equal(node.viewer.game.canonical_bytes(), expected.game.canonical_bytes(), 301, "typed seek matches sequential original playback")
	for held: bool in [false, true]:
		if held:
			context.equal(node.viewer._player.begin_advance().code, Types.Code.READY, "expert request owns displayed state")
		else:
			node._is_scrubbing = true
		node._refresh()
		editor.text = "20"
		editor.text_submitted.emit(editor.text)
		context.equal(node.viewer.current_frame(), 301, "held state refuses typed navigation")
		context.equal(node.viewer.is_seeking(), false, "held submission creates no deferred seek")
		node._is_scrubbing = false
	context.state(node.viewer.current_frame(), node.viewer.game.canonical_bytes())
	expected.terminate()
	node._exit_tree()
	node.free()


# Value: protects=repeated viewing revalidates original history and stops on corruption; fails_when=completion reuses state or skips validation;
# why_new=existing controls cover one playback lifetime only; seam=none
func _repeat_playback(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.viewer.has_method("set_repeat_playback"), true, "viewer supports repeated viewing")
	if not node.viewer.has_method("set_repeat_playback"):
		node._exit_tree()
		node.free()
		return
	context.equal(node.viewer.set_repeat_playback(true), false, "empty viewer cannot repeat")
	var source: Replay = recording(5)
	context.equal(node.viewer.open_bytes(source.to_bytes()), true, "repeat fixture opens")
	node._refresh()
	context.equal(node._repeat.disabled, false, "nonempty recording offers repeat")
	node._repeat.button_pressed = true
	context.equal(node.viewer.repeat_playback(), true, "visible repeat control changes playback policy")
	for speed: int in [1, 4, 16]:
		node.viewer.restart()
		node.viewer.set_playback_speed(speed)
		node.viewer.toggle_play()
		var completed: int = 0
		var prior_frame: int = 0
		for _tick: int in 60:
			node.viewer.tick()
			var frame: int = node.viewer.current_frame()
			var expected: Simulation = Simulation.new()
			for index: int in frame:
				expected.simulate_frame(index, source.inputs(index))
			context.bytes_equal(node.viewer.game.canonical_bytes(), expected.canonical_bytes(), frame, "every repeated frame matches original history")
			context.equal(node.viewer.is_playing, true, "repeat remains playing across clean completion")
			context.equal(node.viewer.playback_speed_quarters(), speed, "repeat preserves selected cadence")
			if frame == source.frame_count() and prior_frame != frame:
				completed += 1
				context.equal(node.viewer.checked_checksum_count(), source.frame_count(), "each completed lap validates all recorded checksums")
				if completed == 2:
					break
			prior_frame = frame
		context.equal(completed, 2, "two full laps complete at every supported cadence extreme")
		node._refresh()
		context.equal(node._play.disabled, false, "final boundary can pause before repeating")
		node._play.pressed.emit()
		context.equal(node.viewer.is_playing, false, "pause cancels automatic repetition")
		var final_bytes: PackedByteArray = node.viewer.game.canonical_bytes()
		node.viewer.tick()
		context.bytes_equal(node.viewer.game.canonical_bytes(), final_bytes, 5, "paused ending stays visible")
		context.equal(node.viewer.set_repeat_playback(false), true, "repeat can be disabled at completion")
		node.viewer.restart()
		node.viewer.toggle_play()
		for _tick: int in 25:
			node.viewer.tick()
		context.equal(node.viewer.current_frame(), 5, "ordinary playback retains final boundary")
		context.equal(node.viewer.is_playing, false, "ordinary playback ends once")
		node.viewer.set_repeat_playback(true)
	node.viewer.restart()
	node.viewer.set_repeat_playback(true)
	node.viewer.toggle_play()
	node.viewer.seek(3)
	context.equal(node.viewer.set_repeat_playback(false), false, "active seek preserves repeat policy")
	node.viewer.tick()
	context.equal(node.viewer.current_frame(), 3, "seek reaches selected boundary")
	context.equal(node.viewer.is_playing, false, "repeat does not restart manual navigation")
	node.viewer.step()
	context.equal(node.viewer.is_playing, false, "manual step remains paused with repeat enabled")
	node._is_scrubbing = true
	node._repeat.button_pressed = false
	context.equal(node.viewer.repeat_playback(), true, "held timeline refuses repeat changes")
	context.equal(node._repeat.button_pressed, true, "refused UI change restores actual repeat policy")
	node._is_scrubbing = false
	var damaged: Replay = recording(5)
	damaged._checksums[4 * Replay.CHECKSUM_BYTES] ^= 1
	node.viewer.open_bytes(damaged.to_bytes())
	node.viewer.toggle_play()
	for _tick: int in 25:
		node.viewer.tick()
	context.equal(node.viewer.current_frame(), 4, "repeat stops at corrupt boundary")
	context.equal(node.viewer.has_failure(), true, "repeat preserves checksum failure")
	context.equal(node.viewer.is_playing, false, "corruption cannot auto-restart")
	context.equal(node.viewer.set_repeat_playback(true), false, "failed playback cannot enable repetition")
	for fault: String in ["none", "terminal", "input_digest"]:
		var terminal: Replay = recording(5)
		var expected: Simulation = Simulation.new()
		for frame: int in 5:
			expected.simulate_frame(frame, terminal.inputs(frame))
		terminal._format_version = Replay.TERMINAL_VERSION
		terminal._terminal_checksum = Simulation.checksum(expected.canonical_bytes())
		if fault == "terminal":
			terminal._terminal_checksum[0] ^= 1
		elif fault == "input_digest":
			terminal._digests[4 * Replay.DIGEST_BYTES] ^= 1
		context.equal(node.viewer.open_bytes(terminal.to_bytes()), true, "terminal repeat fixture opens")
		context.equal(node.viewer.set_repeat_playback(true), true, "healthy imported lifetime enables repeat before validation")
		node.viewer.toggle_play()
		var laps: int = 0
		for _tick: int in 40:
			node.viewer.tick()
			if node.viewer.has_failure():
				break
			if node.viewer._player.is_complete():
				laps += 1
				if laps == 2:
					break
		context.equal(node.viewer.has_failure(), fault != "none", "each repeated lifetime validates terminal and input evidence")
		context.equal(node.viewer.is_playing, fault == "none", "only clean terminal completion repeats")
		context.equal(node.viewer.current_frame(), 4 if fault == "input_digest" else 5, "corruption stops at exact owning boundary")
		if fault != "none":
			var report: Dictionary = JSON.parse_string(node.viewer.failure_report_bytes().get_string_from_utf8())
			context.equal(report.failure.comparison, "input_digest" if fault == "input_digest" else "state_checksum", "repeat preserves exact failure diagnostics")
		else:
			context.equal(laps, 2, "two clean terminal laps complete")
			context.equal(node.viewer.checked_checksum_count(), 6, "each clean lap includes terminal checksum")
			context.bytes_equal(node.viewer.game.canonical_bytes(), expected.canonical_bytes(), 5, "clean terminal repeat preserves original final state")
	var empty: Replay = recording(0)
	empty._format_version = Replay.TERMINAL_VERSION
	empty._terminal_checksum = Simulation.checksum(Simulation.new().canonical_bytes())
	node.viewer.open_bytes(empty.to_bytes())
	context.equal(node.viewer.repeat_playback(), false, "initial-only replacement clears repeat")
	context.equal(node.viewer.set_repeat_playback(true), false, "initial-only recording cannot loop")
	node._refresh()
	context.equal(node._repeat.disabled, true, "initial-only repeat control is disabled")
	node._exit_tree()
	node.free()


# Value: protects=repeating an inspected segment validates each selected ending and original prefix;
# fails_when=loop rewinds skip checks or navigation resumes unexpectedly; why_new=whole-file repeat has no selected boundaries; seam=none
func _repeat_selection(context: RefCounted) -> void:
	var node: Node2D = Scene.instantiate()
	node._ready()
	context.equal(node.viewer.has_method("set_repeat_range"), true, "viewer supports repeating a selected segment")
	if not node.viewer.has_method("set_repeat_range"):
		node._exit_tree()
		node.free()
		return
	context.equal(node.viewer.set_repeat_range(0, 1), false, "unloaded viewer refuses selection")
	_repeat_final_boundary(context, node)
	var source: Replay = recording(310)
	node.viewer.open_bytes(source.to_bytes())
	for invalid: PackedInt64Array in [PackedInt64Array([-1, 5]), PackedInt64Array([5, 5]), PackedInt64Array([6, 5]), PackedInt64Array([0, 311])]:
		context.equal(node.viewer.set_repeat_range(invalid[0], invalid[1]), false, "invalid selection is refused")
	for speed: int in [1, 4, 16]:
		node.viewer.restart()
		context.equal(node.viewer.set_repeat_range(302, 305), true, "selected boundary range is accepted")
		node.viewer.set_repeat_playback(true)
		node.viewer.set_playback_speed(speed)
		node.viewer.toggle_play()
		var endings: int = 0
		var previous: int = -1
		for _tick: int in 80:
			node.viewer.tick()
			var frame: int = node.viewer.current_frame()
			var expected: Simulation = Simulation.new()
			for input_frame: int in frame:
				expected.simulate_frame(input_frame, source.inputs(input_frame))
			context.bytes_equal(node.viewer.game.canonical_bytes(), expected.canonical_bytes(), frame, "selection playback retains original canonical history")
			context.equal(frame <= 305, true, "fast cadence cannot pass selection ending")
			if frame == 305 and previous != frame:
				endings += 1
				context.equal(node.viewer.current_state_coverage_message().contains("recorded checksum matched"), true, "each selected ending is validated before rewind")
				if endings == 2:
					break
			previous = frame
		context.equal(endings, 2, "two selection laps finish at each cadence")
		node.viewer.toggle_play()
		context.equal(node.viewer.is_playing, false, "selected ending can pause")
		node.viewer.seek(2)
		node.viewer.tick()
		context.equal(node.viewer.is_playing, false, "manual seek stays paused despite selection")
		context.equal(node.viewer.current_frame(), 2, "manual seek can inspect outside selected segment")
		context.equal(node.viewer.repeat_range(), PackedInt64Array([302, 305]), "navigation preserves selection")
		node.viewer.set_repeat_playback(false)
		node.viewer.clear_repeat_range()
	context.equal(node.viewer.set_repeat_range(2, 4), true, "short selection is accepted")
	node.viewer.seek(2)
	node.viewer.tick()
	node._refresh()
	node._repeat_start.pressed.emit()
	context.equal(node.viewer.repeat_range()[0], 2, "pointer marks displayed start boundary")
	node.viewer.seek(5)
	node.viewer.tick()
	node._refresh()
	node._repeat_end.pressed.emit()
	context.equal(node.viewer.repeat_range()[1], 5, "pointer marks displayed end boundary")
	node._repeat_clear.pressed.emit()
	context.equal(node.viewer.has_repeat_range(), false, "pointer returns to whole-file repeat")
	node.viewer.set_repeat_range(2, 5)
	node._is_scrubbing = true
	node._repeat_clear.pressed.emit()
	context.equal(node.viewer.has_repeat_range(), true, "timeline hold preserves selection")
	node._is_scrubbing = false
	node.viewer.open_bytes(recording(4).to_bytes())
	context.equal(node.viewer.has_repeat_range(), false, "replacement clears old file boundaries")
	for corrupt_frame: int in [1, 5]:
		var damaged: Replay = recording(8)
		damaged._checksums[corrupt_frame * Replay.CHECKSUM_BYTES] ^= 1
		node.viewer.open_bytes(damaged.to_bytes())
		node.viewer.set_repeat_range(2, 5)
		node.viewer.set_repeat_playback(true)
		node.viewer.toggle_play()
		for _tick: int in 20:
			node.viewer.tick()
		context.equal(node.viewer.has_failure(), true, "corrupt prefix or selected ending stops repetition")
		context.equal(node.viewer.current_frame(), corrupt_frame, "failure stays at exact original boundary")
		context.equal(node.viewer.is_playing, false, "corruption cannot trigger another lap")
	node._exit_tree()
	node.free()


# Value: protects=Play resumes enabled repeat at a completed boundary; fails_when=single-step readiness blocks a new lap;
# why_new=selection tests stop before the file ending and whole-file tests pause without resuming; seam=none
func _repeat_final_boundary(context: RefCounted, node: Node2D) -> void:
	var source: Replay = recording(8)
	var expected: Simulation = Simulation.new()
	for frame: int in source.frame_count():
		expected.simulate_frame(frame, source.inputs(frame))
	source._format_version = Replay.TERMINAL_VERSION
	source._terminal_checksum = Simulation.checksum(expected.canonical_bytes())
	for end: int in [7, 8]:
		for selected: bool in [false, true]:
			for enabled: bool in [false, true]:
				context.equal(node.viewer.open_bytes(source.to_bytes()), true, "resume fixture opens")
				node.viewer.set_playback_speed(4)
				node.viewer.set_repeat_playback(enabled)
				if selected:
					context.equal(node.viewer.set_repeat_range(2, end), true, "selection includes chosen ending")
				context.equal(node.viewer.seek(end), true, "inspect ending before playback")
				while node.viewer.is_seeking():
					node.viewer.tick()
				context.equal(node.viewer.current_frame(), end, "chosen ending is displayed")
				context.equal(node.viewer.is_playing, false, "ending inspection stays paused")
				node._refresh()
				var can_resume: bool = end < 8 or enabled
				context.equal(node._play.disabled, not can_resume, "Play shares repeat-aware readiness at ending")
				context.equal(node._step_button.disabled, end == 8, "final boundary still refuses a single input step")
				node._play.pressed.emit()
				context.equal(node.viewer.is_playing, can_resume, "Play starts enabled repeat from final boundary")
				if can_resume:
					node.viewer.tick()
					while node.viewer.is_seeking():
						node.viewer.tick()
					if selected and enabled:
						context.equal(node.viewer.current_frame(), 2, "selected repeat returns to original start")
					elif end == 8:
						context.equal(node.viewer.current_frame(), 1, "whole-file repeat begins a fresh lap")
					var reference: Simulation = Simulation.new()
					for frame: int in node.viewer.current_frame():
						reference.simulate_frame(frame, source.inputs(frame))
					context.bytes_equal(
						node.viewer.game.canonical_bytes(),
						reference.canonical_bytes(),
						node.viewer.current_frame(),
						"resumed lap preserves original canonical history",
					)
					context.equal(node.viewer.has_failure(), false, "healthy repeat preserves validation")
	node.viewer.open_bytes(source.to_bytes())
	node.viewer.set_repeat_playback(true)
	node.viewer.seek(8)
	while node.viewer.is_seeking():
		node.viewer.tick()
	node.viewer.terminate()
	node._refresh()
	context.equal(node._play.disabled, true, "termination cannot resume repeat")
	node.viewer.toggle_play()
	context.equal(node.viewer.is_playing, false, "terminated lifetime remains stopped")
