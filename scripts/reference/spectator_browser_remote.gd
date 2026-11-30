extends "res://spectator_browser_player.gd"

var host_uuid: String = ""
var host_left: bool = false
var replacement_uuid: String = ""


func _run() -> void:
	if not await _connect_seat(SDK.new()) or not await _join(runtime.room_code) or not await _attach():
		return
	for player: RefCounted in client.get_players():
		if player.id != client.get_player_id():
			host_uuid = player.id
	client.player_left.connect(
		func(uuid: String) -> void:
			if uuid == host_uuid:
				host_left = true
	)
	if runtime.get("replacement") == "host":
		client.player_joined.connect(
			func(info: RefCounted) -> void:
				if host_left:
					replacement_uuid = info.id
		)
	if client.set_ready() != OK:
		_fail("browser remote readiness")
		return
	if not await _begin():
		return
	var host_departure: bool = runtime.browser_fault == "host-departure"
	var boundary: int = DEPARTURE_FRAME if host_departure else FRAMES
	while game.frame < boundary and errors.is_empty() and not completed:
		if not _service():
			break
		var allowance: int = int(JavaScriptBridge.eval("window.fortressRemoteAllowance || 0"))
		if game.frame < allowance:
			var code: int = _step()
			if code not in [S.Code.OK, S.Code.PREDICTION_STALL, S.Code.NETWORK_BACKPRESSURE]:
				_error("remote step %d on frame %d" % [code, game.frame])
		await get_tree().process_frame
	if not errors.is_empty():
		_fail("remote gameplay")
		return
	if not await _wait(func() -> bool: return _recover() and peer.status().confirmed_frame == boundary - 1, "remote final confirmation"):
		return
	if not _verify_history(boundary):
		return
	var receipt: Dictionary = _receipt(boundary)
	JavaScriptBridge.eval("window.fortressRemoteConfirmed=true")
	if not await _wait(_host_fenced.bind(host_departure), "remote host outcome"):
		return
	if runtime.get("replacement") == "host":
		if not await _wait(
			func() -> bool: return not replacement_uuid.is_empty() and JavaScriptBridge.eval("window.fortressReplacementAudit") == replacement_uuid, "replacement host observed"
		):
			return
		if membership.slot(replacement_uuid) != -1 or membership.slot(host_uuid) < 0 or peer.status().confirmed_frame != boundary - 1 or not _verify_history(boundary):
			_fail("replacement host changed the original seated membership or history")
			return
		receipt["replacement_confirmed"] = peer.status().confirmed_frame
		receipt["replacement_uuid"] = replacement_uuid
		JavaScriptBridge.eval("window.fortressReplacementAudited=true")
		if not await _wait(func() -> bool: return JavaScriptBridge.eval("window.fortressReplacementComplete === true"), "replacement host completed"):
			return
	receipt["remote_host_departure_observed"] = host_left
	_emit(receipt)


func _host_fenced(expected_departure: bool) -> bool:
	if expected_departure and host_left:
		return true
	if not expected_departure and JavaScriptBridge.eval("window.fortressHostComplete === true"):
		return true
	if not host_left:
		_service()
	return false
