extends SceneTree

## Exercise the shipped offline example on an installed compatible native addon.
## Run inside a clean project containing the native archive and examples/offline.
const Scene = preload("res://examples/offline/offline.tscn")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const FRAMES: int = 64


func _initialize() -> void:
	var scene: Variant = Scene.instantiate()
	scene._ready()
	if not scene._native_available:
		_fail("compatible native addon unavailable")
		return
	if scene._driver.uses_native_backend() or scene._native_mode:
		_fail("default offline backend must remain GDScript")
		return
	var legacy_session: RefCounted = scene._session
	var legacy_driver: RefCounted = scene._driver
	var button: Button = scene.get_node("OfflineControls/Backend")
	if button.disabled:
		_fail("native backend control is disabled")
		return
	button.pressed.emit()
	if not scene._native_mode or not scene._driver.uses_native_backend() or scene._driver == legacy_driver:
		_fail("native backend control did not replace the GDScript session")
		return
	if scene._session != null or legacy_session.status().lifecycle != Types.Lifecycle.TERMINATED:
		_fail("switching backends did not retire the GDScript session")
		return
	if not button.text.contains("Native") or not scene._label.text.contains("[Native]"):
		_fail("native backend is not visible")
		return
	var native_driver: RefCounted = scene._driver
	scene._toggle_pause()
	for _frame: int in FRAMES:
		scene._step_match()
		if scene._code != Types.Code.OK:
			_fail("native step failed with code %d" % scene._code)
			return
	var status: Types.Status = native_driver.status()
	var stats: Types.Statistics = native_driver.statistics()
	var reference: Simulation = Simulation.new(2, Driver.Native.INPUT_BYTES)
	var zero: PackedByteArray = PackedByteArray([0, 0, 0, 0])
	for frame: int in FRAMES:
		var inputs: Types.FrameInputs = Types.FrameInputs.new([zero.duplicate(), zero.duplicate()], PackedInt32Array([Types.Queue.Status.CONFIRMED, Types.Queue.Status.CONFIRMED]))
		if not reference.simulate_frame(frame, inputs):
			_fail("reference simulation failed at frame %d" % frame)
			return
	if status.current_frame != FRAMES or status.confirmed_frame != FRAMES - 1 or status.lifecycle != Types.Lifecycle.RUNNING:
		_fail("native sync-test frontier differs: frame=%d confirmed=%d" % [status.current_frame, status.confirmed_frame])
		return
	if stats.advanced_frames != FRAMES or stats.rollback_count <= 0 or stats.max_rollback_depth != 2:
		_fail("native rollback evidence differs: advanced=%d rollbacks=%d depth=%d" % [stats.advanced_frames, stats.rollback_count, stats.max_rollback_depth])
		return
	if stats.resimulated_frames != 2 * stats.rollback_count:
		_fail("native resimulated frame count differs: %d" % stats.resimulated_frames)
		return
	if scene._simulation.canonical_bytes() != reference.canonical_bytes():
		_fail("native example canonical state differs after 64 frames")
		return
	if scene._presentation.pulse_count != 8:
		_fail("native example pulse count differs: %d" % scene._presentation.pulse_count)
		return
	var state_hex: String = scene._simulation.canonical_bytes().hex_encode()
	print(
		"Native offline example: native frames=%d rollbacks=%d depth=%d resimulated=%d pulses=%d state=%s"
		% [status.current_frame, stats.rollback_count, stats.max_rollback_depth, stats.resimulated_frames, scene._presentation.pulse_count, state_hex]
	)
	button.pressed.emit()
	if scene._native_mode or scene._driver.uses_native_backend() or scene._session == null:
		_fail("backend toggle did not return to GDScript")
		return
	if native_driver.status().lifecycle != Types.Lifecycle.TERMINATED:
		_fail("returning to GDScript did not retire the native driver")
		return
	scene._toggle_pause()
	scene._step_match()
	if scene._code != Types.Code.OK or scene._session.status().current_frame != 1:
		_fail("GDScript fallback did not advance")
		return
	print("Native offline example: GDScript control frames=1")
	scene._exit_tree()
	if native_driver.status().lifecycle != Types.Lifecycle.TERMINATED or scene._session.status().lifecycle != Types.Lifecycle.TERMINATED:
		_fail("scene exit did not retire playback")
		return
	scene.free()
	print("Native offline example: pass")
	quit(0)


func _fail(message: String) -> void:
	printerr("Native offline example failed: " + message)
	quit(1)
