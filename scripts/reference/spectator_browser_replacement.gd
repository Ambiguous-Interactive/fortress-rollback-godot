extends "res://spectator_browser_player.gd"

const RowStream = preload("res://addons/fortress_rollback/core/spectator_stream.gd")

var spectator_id: String = ""


func _run() -> void:
	JavaScriptBridge.eval("window.fortressReplacementBooted=true")
	print("FORTRESS_SPECTATOR_STAGE replacement_booted")
	while not completed and not JavaScriptBridge.eval("window.fortressReplacementStart !== undefined"):
		await get_tree().process_frame
	if completed:
		return
	var activation: Dictionary = JSON.parse_string(JavaScriptBridge.eval("JSON.stringify(window.fortressReplacementStart)"))
	started = Time.get_ticks_usec()
	if not await _connect_seat(SDK.new()):
		return
	var replacing_host: bool = runtime.replacement == "host"
	var original_row: PackedByteArray = String(activation.row).hex_decode()
	if original_row.size() != RowStream.HEADER_BYTES + 4 or original_row[5] != RowStream.ROW:
		_fail("replacement requires an original buffered row")
		return
	if replacing_host:
		if not await _join(activation.room_code, true):
			return
	else:
		client.spectator_joined.connect(
			func(info: RefCounted) -> void:
				spectator_id = info.spectator_id,
		)
		client.spectator_join_failed.connect(
			func(_reason: String, _code: int) -> void:
				_error("replacement spectator join failed"),
		)
		client.game_data_binary_received.connect(_record_replay.bind(original_row))
		if client.join_as_spectator(GAME_NAME, activation.room_code, "replacement-viewer") != OK:
			_fail("replacement spectator request")
			return
		if not await _wait(
			func() -> bool:
				return not spectator_id.is_empty(),
			"replacement spectator join",
		):
			return
	var joined_id: String = client.get_player_id() if replacing_host else spectator_id
	if joined_id.is_empty() or (not replacing_host and not client.get_player_id().is_empty()):
		_fail("replacement SDK identity")
		return
	JavaScriptBridge.eval(
		"window.fortressReplacementJoin=" + JSON.stringify({ "uuid": joined_id, "room": client.get_room_id(), "code": client.get_room_code(), "seated": replacing_host })
	)
	print("FORTRESS_SPECTATOR_STAGE replacement_joined")
	var row_released: Callable = func() -> bool:
		return JavaScriptBridge.eval("window.fortressSendReplacementRow === true")
	if replacing_host and not await _wait(row_released, "replacement row release"):
		return
	if replacing_host and client.send_game_data_binary(original_row) != OK:
		_fail("replacement host SDK row send")
		return
	if not await _wait(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressReplacementComplete === true"),
		"replacement completed",
	):
		return
	_emit({ "passed": true })


func _record_replay(sender: String, encoding: int, bytes: PackedByteArray, original: PackedByteArray) -> void:
	if encoding == 1 and bytes == original:
		JavaScriptBridge.eval("window.fortressReplacementSender=" + JSON.stringify(sender))
