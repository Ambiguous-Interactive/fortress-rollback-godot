extends Node2D

const Lobby = preload("res://examples/online/lobby.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const DiagnosticTrace = preload("res://addons/fortress_rollback/core/diagnostic_trace.gd")
const REPLAY_FILENAME: String = "fortress-online.frrp"
const REPLAY_WARNING_FRAMES: int = 300
const PROMOTION_REASON_LIMIT: int = 256
const PROMOTION_ELLIPSIS: String = "..."
const GDSCRIPT_RELAY: int = 3
const COLORS: Array[Color] = [Color.CORAL, Color.CORNFLOWER_BLUE, Color.GOLD, Color.MEDIUM_SEA_GREEN]
var controller: Lobby = Lobby.new()
var endpoint: LineEdit
var player_name: LineEdit
var room_code: LineEdit
var backend_choice: OptionButton
var room_size: SpinBox
var create_button: Button
var join_button: Button
var ready_button: Button
var start_button: Button
var leave_button: Button
var diagnostics_button: Button
var trace_checkbox: CheckBox
var replay_checkbox: CheckBox
var inspect_button: Button
var watch_button: Button
var finish_replay_button: Button
var resume_match_button: Button
var replay_button: Button
var raise_delay_button: Button
var apply_delay_button: Button
var promote_button: Button
var _replay_notice: String = ""
var _promotion_notice: String = ""
var _status: Label


func _ready() -> void:
	var panel: VBoxContainer = VBoxContainer.new()
	panel.position = Vector2(24, 16)
	panel.custom_minimum_size = Vector2(680, 0)
	add_child(panel)
	var title: Label = Label.new()
	title.text = "Online rollback"
	panel.add_child(title)
	endpoint = _field(panel, "SignalFish endpoint", "ws://127.0.0.1:8080/v3/ws")
	player_name = _field(panel, "Player name", "Player")
	room_code = _field(panel, "Room code (blank to create)", "")
	var settings: HBoxContainer = HBoxContainer.new()
	panel.add_child(settings)
	backend_choice = OptionButton.new()
	backend_choice.add_item("GDScript / WebRTC")
	backend_choice.add_item("Native / WebRTC")
	backend_choice.add_item("Native / relay")
	backend_choice.add_item("GDScript / relay")
	settings.add_child(backend_choice)
	var count_label: Label = Label.new()
	count_label.text = "Players"
	settings.add_child(count_label)
	room_size = SpinBox.new()
	room_size.min_value = 2
	room_size.max_value = 8
	room_size.value = 2
	settings.add_child(room_size)
	var buttons: HBoxContainer = HBoxContainer.new()
	panel.add_child(buttons)
	create_button = _button(buttons, "Create room", _create)
	join_button = _button(buttons, "Join room", _join)
	ready_button = _button(buttons, "Ready", _ready_player)
	start_button = _button(buttons, "Start", _start_game)
	leave_button = _button(buttons, "Leave / new room", _leave)
	diagnostics_button = _button(buttons, "Diagnostics", _export_diagnostics)
	trace_checkbox = CheckBox.new()
	trace_checkbox.text = "Include game state and inputs in diagnostics (choose before Ready)"
	panel.add_child(trace_checkbox)
	inspect_button = _button(panel, "Inspect diagnostic file", _inspect_diagnostic)
	var replay_row: HBoxContainer = HBoxContainer.new()
	replay_checkbox = CheckBox.new()
	replay_checkbox.text = "Record replay: first 10 minutes (choose before Ready)"
	panel.add_child(replay_checkbox)
	panel.add_child(replay_row)
	finish_replay_button = _button(replay_row, "Finish replay", _finish_replay)
	resume_match_button = _button(replay_row, "Resume match", _resume_match)
	replay_button = _button(replay_row, "Download replay", _export_replay)
	watch_button = _button(replay_row, "Watch replay", _watch_replay)
	var delay_row: HBoxContainer = HBoxContainer.new()
	panel.add_child(delay_row)
	raise_delay_button = _button(delay_row, "Raise input delay (=)", _raise_input_delay)
	raise_delay_button.tooltip_text = "Apply your moves one frame later to reduce corrections. This cannot be undone during this match."
	apply_delay_button = _button(delay_row, "Apply suggested delay (R)", _apply_suggested_delay)
	promote_button = _button(delay_row, "Request mesh", _request_mesh_promotion)
	promote_button.tooltip_text = "Ask the server to switch this GDScript relay match to WebRTC mesh."
	if not controller.mesh_promotion_result.is_connected(_on_mesh_promotion_result):
		controller.mesh_promotion_result.connect(_on_mesh_promotion_result)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(_status)
	_update_status()


func _physics_process(_delta: float) -> void:
	var focused: Control = get_viewport().gui_get_focus_owner()
	var buttons: int = 0
	if not focused is LineEdit:
		buttons = (
			_pressed(KEY_A, KEY_LEFT) * Simulation.LEFT + _pressed(KEY_D, KEY_RIGHT) * Simulation.RIGHT
			+ _pressed(KEY_W, KEY_UP) * Simulation.UP + _pressed(KEY_S, KEY_DOWN) * Simulation.DOWN
		)
	controller.tick(Time.get_ticks_usec(), buttons)
	_update_status()
	queue_redraw()


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and (event.ctrl_pressed or event.alt_pressed or event.meta_pressed or (event.shift_pressed and event.keycode != KEY_EQUAL)):
		return
	if not _can_change_delay():
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_EQUAL, KEY_KP_ADD]:
		_raise_input_delay()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_R:
		_apply_suggested_delay()


func _raise_input_delay() -> void:
	if not _can_change_delay():
		return
	_release_gameplay_focus()
	var code: int = controller.game_match.raise_input_delay()
	controller.message = "Input delay raised." if code == Lobby.Match.Types.Code.OK else "Input delay unchanged: %s (code %d)." % [Lobby.Match.Types.reason_text(code), code]
	_update_status()


func _apply_suggested_delay() -> void:
	if not _can_change_delay() or controller.game_match.suggested_delay < 0:
		return
	_release_gameplay_focus()
	var code: int = controller.game_match.apply_suggested_delay()
	controller.message = (
		"Suggested input delay applied."
		if code == Lobby.Match.Types.Code.OK
		else "Input delay unchanged: %s (code %d)." % [Lobby.Match.Types.reason_text(code), code]
	)
	_update_status()


func _request_mesh_promotion() -> void:
	_release_gameplay_focus()
	var code: int = controller.promote_to_mesh()
	if code == OK:
		_promotion_notice = "Mesh promotion requested. Waiting for the server decision."
	elif code == ERR_BUSY:
		_promotion_notice = "Mesh promotion is already pending."
	else:
		_promotion_notice = "Mesh promotion is unavailable for this room (code %d)." % code
	_update_status()


func _on_mesh_promotion_result(result: RefCounted) -> void:
	var kind: String = str(result.get("result_type"))
	var data: Variant = result.get("data")
	if kind == "SessionPromoted":
		_promotion_notice = "Mesh promotion accepted. WebRTC links replace relay as they connect."
	elif kind == "OperationFailed":
		var reason: String = ""
		if data is Dictionary:
			reason = _promotion_reason_text(data.get("reason", ""))
		_promotion_notice = "Mesh promotion refused" + (": " + reason if not reason.is_empty() else "") + ". The match continues on relay."
	else:
		_promotion_notice = "Mesh promotion finished (%s)." % _promotion_reason_text(kind)


static func _promotion_reason_text(value: Variant) -> String:
	if not value is String:
		return ""
	var text: String = value
	var result: String = ""
	var index: int = 0
	while index < text.length():
		var code: int = text.unicode_at(index)
		var token: String = ("\\u%04x" % code) if _unsafe_display_code(code) else text[index]
		if result.length() + token.length() > PROMOTION_REASON_LIMIT:
			break
		result += token
		index += 1
	if index < text.length():
		if result.length() + PROMOTION_ELLIPSIS.length() > PROMOTION_REASON_LIMIT:
			result = result.left(PROMOTION_REASON_LIMIT - PROMOTION_ELLIPSIS.length())
		result += PROMOTION_ELLIPSIS
	return result


static func _unsafe_display_code(code: int) -> bool:
	if code <= 0x1F or (code >= 0x7F and code <= 0x9F):
		return true
	if code in [0xAD, 0x061C, 0x06DD, 0x070F, 0x0890, 0x0891, 0x08E2, 0x180E, 0xFEFF, 0xFFF9, 0xFFFA, 0xFFFB, 0x110BD, 0x110CD, 0xE0001]:
		return true
	if code >= 0x0600 and code <= 0x0605:
		return true
	if code >= 0x200B and code <= 0x200F:
		return true
	if code >= 0x2028 and code <= 0x202E:
		return true
	if code >= 0x2060 and code <= 0x206F:
		return true
	if code >= 0x13430 and code <= 0x1343F:
		return true
	if code >= 0x1BCA0 and code <= 0x1BCA3:
		return true
	if code >= 0x1D173 and code <= 0x1D17A:
		return true
	return code >= 0xE0020 and code <= 0xE007F


func _release_gameplay_focus() -> void:
	if is_inside_tree() and _can_change_delay():
		get_viewport().gui_release_focus()


func _can_change_delay() -> bool:
	var game: Lobby.Match = controller.game_match
	return (
		controller.state == "playing" and game.has_started and game.failure.is_empty() and not game.replay_finishing and game.local_slot >= 0
		and not game.driver.uses_native_backend() and game.peer.network_status().state == "running" and game.peer.status().lifecycle == Lobby.Match.Types.Lifecycle.RUNNING
	)


func _exit_tree() -> void:
	controller.disconnect_room()


func _pressed(first: Key, second: Key) -> int:
	return int(Input.is_physical_key_pressed(first) or Input.is_physical_key_pressed(second))


func _field(parent: Node, caption: String, value: String) -> LineEdit:
	var row: HBoxContainer = HBoxContainer.new()
	parent.add_child(row)
	var label: Label = Label.new()
	label.text = caption
	label.custom_minimum_size.x = 220
	row.add_child(label)
	var field: LineEdit = LineEdit.new()
	field.text = value
	field.custom_minimum_size.x = 440
	row.add_child(field)
	return field


func _button(parent: Node, caption: String, callback: Callable) -> Button:
	var button: Button = Button.new()
	button.text = caption
	button.pressed.connect(callback)
	parent.add_child(button)
	return button


func _inspect_diagnostic() -> void:
	get_tree().change_scene_to_file("res://examples/online/diagnostic.tscn")


func _watch_replay() -> void:
	get_tree().change_scene_to_file("res://examples/online/replay.tscn")


func _create() -> void:
	_connect_room("")
	_update_status()


func _join() -> void:
	if room_code.text.strip_edges().is_empty():
		controller.message = "Enter the room code shared by the creator."
	else:
		_connect_room(room_code.text)
	_update_status()


func _connect_room(code: String) -> void:
	_promotion_notice = ""
	var server: String = endpoint.text.strip_edges()
	var now_us: int = Time.get_ticks_usec()
	var players: int = int(room_size.value)
	if backend_choice.selected == 0:
		controller.connect_room(server, player_name.text, code, now_us, players)
		return
	if backend_choice.selected == GDSCRIPT_RELAY:
		controller.connect_relay_room(server, player_name.text, code, now_us, players)
		return
	var route: String = "relay" if backend_choice.selected == 2 else "mesh"
	controller.connect_native_room(server, player_name.text, code, now_us, players, route)


func _ready_player() -> void:
	if not controller.has_readied and controller.backend == "legacy":
		controller.game_match.capture_trace = controller.player_count == 2 and trace_checkbox.button_pressed
		controller.game_match.record_replay = replay_checkbox.button_pressed
	if controller.ready() == OK:
		get_viewport().gui_release_focus()
	_update_status()


func _start_game() -> void:
	controller.start()
	get_viewport().gui_release_focus()
	_update_status()


func _leave() -> void:
	_replay_notice = ""
	_promotion_notice = ""
	controller.leave(Time.get_ticks_usec())
	room_code.text = ""
	_update_status()


func _update_status() -> void:
	var connected: bool = controller.client != null
	var leaving: bool = controller.state == "leaving"
	var native: bool = controller.backend == "native" if connected else backend_choice.selected in [1, 2]
	var target: int = controller.player_count if connected else int(room_size.value)
	raise_delay_button.disabled = not _can_change_delay()
	apply_delay_button.disabled = raise_delay_button.disabled or controller.game_match.suggested_delay < 0
	promote_button.disabled = not controller.can_promote_to_mesh()
	var game: Lobby.Match = controller.game_match
	var can_finish_replay: bool = false
	var can_resume: bool = controller.state == "playing" and game.can_resume_match()
	watch_button.disabled = connected
	inspect_button.disabled = connected
	create_button.disabled = connected
	join_button.disabled = connected
	leave_button.disabled = not connected or leaving
	diagnostics_button.disabled = controller.game_match.local_slot < 0
	trace_checkbox.disabled = controller.has_readied or native or target != 2
	replay_checkbox.disabled = controller.has_readied or native
	replay_button.disabled = not controller.game_match.has_recorded_replay
	endpoint.editable = not connected
	player_name.editable = not connected
	room_code.editable = not connected
	backend_choice.disabled = connected
	room_size.editable = not connected
	if connected and not leaving and not controller.room_code().is_empty():
		room_code.text = controller.room_code()
	var players: int = controller.client.call("get_players").size() if connected else 0
	ready_button.disabled = controller.state != "lobby" or controller.has_readied or players != controller.player_count
	start_button.disabled = controller.state != "lobby" or not controller.is_creator or not controller.has_readied or not controller.all_ready
	_status.text = "%s\n%s\nRoom: %s | players: %d / %d" % [controller.state.capitalize(), controller.message, controller.room_code(), players, target]
	if not _replay_notice.is_empty():
		_status.text += "\n" + _replay_notice
	if not _promotion_notice.is_empty():
		_status.text += "\n" + _promotion_notice
	if game.local_slot >= 0:
		var state: Lobby.Match.Types.Status = game.status()
		_status.text += (
			"\nYou: player %d | frame %d | confirmed %d | delay %d%s | stalls %d | event %s"
			% [
				game.local_slot + 1,
				state.current_frame,
				state.confirmed_frame,
				0 if native else game.peer.input_delay(game.local_slot),
				" (= raises)" if _can_change_delay() else "",
				game.stalls,
				game.latest_event,
			]
		)
		if game.suggested_delay >= 0:
			_status.text += "\nSuggested delay for this connection: %d%s" % [game.suggested_delay, " (R applies)" if _can_change_delay() else ""]
		var recording: Lobby.Match.Types.RecordingStatus = game.peer.recording_status()
		can_finish_replay = (
			controller.state == "playing" and game.has_started and game.failure.is_empty() and game.record_replay
			and not game.replay_finishing and recording.capacity_frames > 0 and recording.omitted_frames == 0
		)
		if recording.capacity_frames > 0:
			_status.text += "\nReplay: %d/%d frames recorded | %d pending" % [recording.finalized_frames, recording.capacity_frames, recording.pending_frames]
			if recording.omitted_frames > 0:
				_status.text += " | %d later frames omitted" % recording.omitted_frames
				_status.text += "\nReplay recording limit passed. Later gameplay and its final state are outside the recording."
			elif can_finish_replay:
				var remaining: int = recording.capacity_frames - recording.finalized_frames - recording.pending_frames
				if remaining == 0:
					_status.text += "\nReplay recording limit reached. Press Finish replay now to include the final state."
				elif remaining <= REPLAY_WARNING_FRAMES:
					_status.text += "\nReplay limit in %d simulated frames. Press Finish replay now to include the final state." % remaining
		if game.replay_finishing:
			if game.replay_captured:
				_status.text += "\nReplay final state captured. Download the replay, then leave the room."
			elif game.replay_capture_code in [Lobby.Match.Types.Code.PREDICTION_STALL, Lobby.Match.Types.Code.NETWORK_BACKPRESSURE]:
				_status.text += "\nFinishing replay: waiting for confirmed inputs and correction."
			else:
				_status.text += "\nFinal-state evidence unavailable: %s (code %d)." % [Lobby.Match.Types.reason_text(game.replay_capture_code), game.replay_capture_code]
		var counts: Lobby.Match.Types.Statistics = game.driver.statistics() if native else game.peer.statistics()
		_status.text += (
			"\nRollbacks: %d | max depth: %d | replayed frames: %d | relay links: %d"
			% [counts.rollback_count, counts.max_rollback_depth, counts.resimulated_frames, game.fallback.status().relay_peers.size()]
		)
	finish_replay_button.disabled = not can_finish_replay
	resume_match_button.visible = can_resume


## Export selected observations and explicitly enabled game evidence; no SDK config or room/player identities.
func diagnostic_report() -> Dictionary:
	var game: Lobby.Match = controller.game_match
	var report: Dictionary = game.peer.diagnostics()
	if game.driver.uses_native_backend():
		var state: Lobby.Match.Types.Status = game.status()
		report = {
			"backend": "native",
			"frame": state.current_frame,
			"confirmed_frame": state.confirmed_frame,
			"reason": Lobby.Match.Types.reason_text(state.reason),
			"terminal_detail": game.driver.native_terminal_detail(),
		}
	report["engine"] = Engine.get_version_info().string
	var transport: Dictionary = game.fallback.status()
	report["transport"] = { "relay_links": transport.relay_peers.size(), "pending_packets": transport.pending_packets, "pending_bytes": transport.pending_bytes }
	return report


## Owned UTF-8 JSON used by the diagnostic download and native clipboard.
func diagnostic_report_bytes() -> PackedByteArray:
	return DiagnosticTrace.to_json(diagnostic_report()).to_utf8_buffer()


func _export_diagnostics() -> void:
	_release_gameplay_focus()
	var bytes: PackedByteArray = diagnostic_report_bytes()
	if OS.has_feature("web"):
		JavaScriptBridge.download_buffer(bytes, "fortress-diagnostics.json", "application/json")
	else:
		DisplayServer.clipboard_set(bytes.get_string_from_utf8())


func _finish_replay() -> void:
	var code: int = controller.game_match.finish_replay()
	_replay_notice = (
		"Gameplay stopped while final replay inputs settle."
		if code == Lobby.Match.Types.Code.OK
		else "Could not finish replay: %s (code %d)." % [Lobby.Match.Types.reason_text(code), code]
	)
	_update_status()


func _resume_match() -> void:
	if controller.state != "playing":
		return
	var code: int = controller.game_match.resume_match()
	if code == Lobby.Match.Types.Code.OK:
		_release_gameplay_focus()
		_replay_notice = "Match resumed."
	else:
		_replay_notice = "Could not resume match: %s (code %d)." % [Lobby.Match.Types.reason_text(code), code]
	_update_status()


## Owned recording; an empty input prefix is available only with captured final-state evidence.
func replay_bytes() -> PackedByteArray:
	var recording: Replay = controller.game_match.peer.replay()
	if recording == null or (recording.frame_count() == 0 and recording.checksum(0).is_empty()):
		return PackedByteArray()
	return recording.to_bytes()


func _export_replay() -> void:
	_release_gameplay_focus()
	var bytes: PackedByteArray = replay_bytes()
	if bytes.is_empty():
		_replay_notice = "No confirmed replay frames are available yet."
	elif OS.has_feature("web"):
		JavaScriptBridge.download_buffer(bytes, REPLAY_FILENAME, "application/octet-stream")
		_replay_notice = "Replay download requested: " + REPLAY_FILENAME + (" (final state included)" if controller.game_match.replay_captured else " (no final-state evidence)")
	else:
		var path: String = "user://" + REPLAY_FILENAME
		var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			_replay_notice = "Could not save replay (%d): %s" % [FileAccess.get_open_error(), path]
		else:
			file.store_buffer(bytes)
			file.flush()
			_replay_notice = "Replay saved: " + ProjectSettings.globalize_path(path) if file.get_error() == OK else "Could not write replay: " + path
	_update_status()


func _draw() -> void:
	var origin: Vector2 = Vector2(24, maxf(310, to_local(_status.get_global_rect().end).y + 16))
	var available: Vector2 = get_viewport_rect().size - origin - Vector2(16, 16)
	var scale_factor: float = clampf(minf(available.x / 480.0, available.y / 300.0), 0.1, 1.0)
	draw_set_transform(origin, 0.0, Vector2.ONE * scale_factor)
	draw_rect(Rect2(Vector2.ZERO, Vector2(480, 300)), Color(0.08, 0.10, 0.15))
	var game: Simulation = controller.game_match.game
	for player: int in game.x.size():
		var position: Vector2 = Vector2(game.x[player], game.y[player])
		var tint: Color = COLORS[game.color[player]]
		draw_circle(position, 12, tint)
		draw_string(ThemeDB.fallback_font, position + Vector2(-4, 5), str(player + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color.BLACK)
