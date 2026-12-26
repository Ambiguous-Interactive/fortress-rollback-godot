extends Node2D

const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Presentation = preload("res://examples/offline/presentation.gd")
const COLORS: Array[Color] = [Color.CORAL, Color.CORNFLOWER_BLUE, Color.GOLD, Color.MEDIUM_SEA_GREEN]

var _session: Session = Session.new()
var _simulation: Simulation = Simulation.new()
var _presentation: Presentation = Presentation.new()
var _driver: Driver
var _label: Label
var _code: int = Types.Code.OK
var _is_paused: bool = false
var _controls: HBoxContainer
var _pause_button: Button
var _step_button: Button
var _restart_button: Button
var _backend_button: Button
var _native_available: bool = false
var _use_native: bool = false
var _native_mode: bool = false
var _previous_positions: Array[Vector2] = [Vector2(120, 160), Vector2(360, 160)]
var _current_positions: Array[Vector2] = [Vector2(120, 160), Vector2(360, 160)]


func _ready() -> void:
	_native_available = Driver.Native.sync_test_available()
	_label = Label.new()
	_label.position = Vector2(24, 24)
	_label.size.x = 504
	_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_label)
	_controls = HBoxContainer.new()
	_controls.name = "OfflineControls"
	_controls.add_theme_constant_override("separation", 12)
	add_child(_controls)
	for action: String in ["Pause", "Step", "Restart"]:
		var button: Button = Button.new()
		button.name = action
		button.focus_mode = Control.FOCUS_NONE
		_controls.add_child(button)
	_pause_button = _controls.get_node("Pause")
	_pause_button.pressed.connect(_toggle_pause)
	_step_button = _controls.get_node("Step")
	_step_button.text = "Step frame (N)"
	_step_button.pressed.connect(_step_match)
	_restart_button = _controls.get_node("Restart")
	_restart_button.text = "Restart (R)"
	_restart_button.pressed.connect(_restart)
	_backend_button = Button.new()
	_backend_button.name = "Backend"
	_backend_button.focus_mode = Control.FOCUS_NONE
	_backend_button.pressed.connect(_toggle_backend)
	_controls.add_child(_backend_button)
	_restart()


func _restart() -> void:
	if _is_busy():
		return
	var candidate_native: bool = _use_native and _native_available
	var candidate_game: Simulation = Simulation.new() if not candidate_native else Simulation.new(2, Driver.Native.INPUT_BYTES)
	var candidate_driver: Driver = Driver.new()
	var candidate_session: Session = null
	if candidate_native:
		candidate_native = candidate_driver.configure_native_sync_test(2, candidate_game, candidate_game.snapshot_bytes()) == Types.Code.OK
		if not candidate_native:
			_use_native = false
			_native_available = false
	if not candidate_native:
		var config: Config = Config.new()
		config.check_distance = 8
		config.max_prediction_frames = 8
		config.history_slots = 9
		config.max_snapshot_bytes = Simulation.SNAPSHOT_BYTES
		config.storage_budget_bytes = config.required_storage_bytes()
		candidate_session = Session.new()
		if candidate_session.configure(config) != Types.Code.OK:
			return
		candidate_game = Simulation.new()
		candidate_driver = Driver.new(candidate_session, candidate_game)
	if _driver != null:
		_driver.terminate()
	if _session != null:
		_session.terminate()
	_session = candidate_session
	_simulation = candidate_game
	_presentation = Presentation.new()
	_driver = candidate_driver
	_native_mode = candidate_native
	_code = Types.Code.OK
	_is_paused = false
	_current_positions = [Vector2(_simulation.x[0], _simulation.y[0]), Vector2(_simulation.x[1], _simulation.y[1])]
	_previous_positions = _current_positions.duplicate()
	_update_label()


func _exit_tree() -> void:
	if _driver != null:
		_driver.terminate()
	if _session != null:
		_session.terminate()


func _notification(what: int) -> void:
	if what == MainLoop.NOTIFICATION_APPLICATION_FOCUS_OUT and _label != null:
		_is_paused = true
		_update_label()


func _is_busy() -> bool:
	if _driver != null and _driver._is_stepping:
		return true
	return _session != null and _session._mutation_code() == Types.Code.BUSY


func _status() -> Types.Status:
	return _driver.status()


func _physics_process(_delta: float) -> void:
	if _is_busy():
		_code = Types.Code.BUSY
	elif not _is_paused and _can_service():
		_advance_match()
	_update_label()


func _can_service() -> bool:
	return not _is_busy() and _code in [Types.Code.OK, Types.Code.BUSY]


func _toggle_pause() -> void:
	if _can_service():
		_is_paused = not _is_paused
	_update_label()


func _toggle_backend() -> void:
	if _is_busy() or not _native_available:
		return
	_use_native = not _use_native
	_restart()


func _step_match() -> void:
	if _is_paused and _can_service():
		_advance_match()
	_update_label()


func _advance_match() -> void:
	_previous_positions = _current_positions.duplicate()
	var frame: int = _status().current_frame
	var left: int = _buttons(KEY_A, KEY_D, KEY_W, KEY_S)
	var right: int = _buttons(KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN)
	if _native_mode:
		var first: PackedByteArray = PackedByteArray()
		first.resize(Driver.Native.INPUT_BYTES)
		first.encode_u32(0, left)
		var second: PackedByteArray = PackedByteArray()
		second.resize(Driver.Native.INPUT_BYTES)
		second.encode_u32(0, right)
		var rows: Array[PackedByteArray] = [first, second]
		# Time is only the driver's monotonic poll input; simulation never reads it.
		_code = _driver.step_local(Time.get_ticks_usec(), rows).code
	else:
		var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, frame, PackedByteArray([left])), Driver.LocalInput.new(1, frame, PackedByteArray([right]))]
		_code = _driver.step(Time.get_ticks_usec(), samples).code
	if _code == Types.Code.OK:
		_presentation.reconcile(_simulation)
		for player: int in range(2):
			_current_positions[player] = Vector2(_simulation.x[player], _simulation.y[player])


func _process(_delta: float) -> void:
	var viewport_size: Vector2 = get_viewport_rect().size
	var fit: float = minf(viewport_size.x / 552.0, viewport_size.y / maxf(456.0, _board_top() + 324.0))
	scale = Vector2(fit, fit)
	queue_redraw()


func _unhandled_key_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	if event.alt_pressed or event.ctrl_pressed or event.meta_pressed or event.shift_pressed:
		return
	match event.keycode:
		KEY_R:
			_restart()
		KEY_P:
			_toggle_pause()
		KEY_N:
			_step_match()
		KEY_B:
			_toggle_backend()


func _buttons(left: Key, right: Key, up: Key, down: Key) -> int:
	return (
		int(Input.is_physical_key_pressed(left)) * Simulation.LEFT + int(Input.is_physical_key_pressed(right)) * Simulation.RIGHT
		+ int(Input.is_physical_key_pressed(up)) * Simulation.UP + int(Input.is_physical_key_pressed(down)) * Simulation.DOWN
	)


func _update_label() -> void:
	var status: String = "PAUSED" if _is_paused else "running"
	var busy: bool = _is_busy()
	var current: Types.Status = _status()
	if busy:
		status = "WAITING FOR ACTIVE WORK"
	elif current.lifecycle == Types.Lifecycle.TERMINATED:
		_code = current.reason
		status = "STOPPED: %s (code %d, failure frame %d)" % [Types.reason_text(_code), _code, current.failure_frame]
	elif _code not in [Types.Code.OK, Types.Code.BUSY]:
		status = "STOPPED: %s (code %d)" % [Types.reason_text(_code), _code]
	_pause_button.disabled = not _can_service()
	_pause_button.text = "Resume (P)" if _is_paused else "Pause (P)"
	_step_button.disabled = _pause_button.disabled or not _is_paused
	_restart_button.disabled = busy
	_backend_button.visible = _native_available
	_backend_button.disabled = busy or not _native_available
	_backend_button.text = "Backend: Native (B)" if _native_mode else "Backend: GDScript (B)"
	var backend_help: String = " | B: backend" if _native_available else ""
	_label.text = (
		(
			"Offline rollback sync-test [%s]: %s\nFrame: %d | Rewind distance: %d | Unique pulses: %d\n"
			+ "Player 1: WASD | Player 2: arrow keys\nR: restart | P: pause | N: step frame%s\n" + "Pulses use snapshotted randomness and delayed events."
		)
		% ["Native" if _native_mode else "GDScript", status, current.current_frame, 2 if _native_mode else 8, _presentation.pulse_count, backend_help]
	)

	_controls.position = Vector2(24, _label.position.y + _label.get_minimum_size().y + 8)


func _board_top() -> float:
	return _controls.position.y + _controls.get_minimum_size().y + 16.0


func _draw() -> void:
	draw_rect(Rect2(24, _board_top(), 480, 300), Color(0.08, 0.10, 0.15))
	for player: int in range(2):
		var interpolated: Vector2 = (
			_current_positions[player]
			if _is_paused
			else _previous_positions[player].lerp(_current_positions[player], Engine.get_physics_interpolation_fraction())
		)
		var position: Vector2 = Vector2(24, _board_top()) + interpolated
		var tint: Color = COLORS[_simulation.color[player]]
		draw_circle(position, 12, tint)
		draw_string(ThemeDB.fallback_font, position + Vector2(-4, 5), str(player + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color.BLACK)
		# Rebuild this reversible visual from corrected state instead of spawning in callbacks.
		if _simulation.event_frame[player] >= 0 and _simulation.frame - _simulation.event_frame[player] <= 8:
			draw_arc(position, 20, 0, TAU, 32, tint, 3)
