extends SceneTree

const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const SYNC_TIMEOUT_MS: int = 20000

var _drivers: Array[Driver] = []
var _games: Array[Simulation] = []
var _tick: int = 0
var _sample: Array[PackedByteArray] = [PackedByteArray([0, 0, 0, 0])]


func _initialize() -> void:
	for probe: Callable in [_liveness, _desync, _sync_timeout]:
		if not probe.call():
			printerr("Native P2P event witness failed: %s" % probe.get_method())
			quit(1)
			return
	quit(0)


func _start(count: int, divergent: bool = false) -> bool:
	_drivers.clear()
	_games.clear()
	for slot: int in count:
		var game: Simulation = Simulation.new(2, 4)
		if divergent and slot == 1:
			game.rng_state = 1702
		var driver: Driver = Driver.new()
		var roster: PackedInt32Array = PackedInt32Array([0, 7] if slot == 0 else [3, 0])
		if driver.configure_native(roster, game, game.snapshot_bytes()) != Types.Code.OK:
			return false
		_drivers.append(driver)
		_games.append(game)
		var status: Types.Status = driver.status()
		if status.current_frame != 0 or status.confirmed_frame != -1 or status.failure_frame != -1:
			return false
	return true


func _step(slot: int) -> Driver.StepResult:
	_tick += 1
	return _drivers[slot].step_local(_tick, _sample)


func _exchange(sender: int) -> bool:
	var from: int = 3 if sender == 0 else 7
	var destination: int = 7 if sender == 0 else 3
	for packet: Dictionary in _drivers[sender].drain_native_packets():
		if packet.endpoint != destination or not _drivers[1 - sender].receive_native(from, packet.bytes):
			return false
	return true


func _sync() -> bool:
	for slot: int in 2:
		var wait: Driver.StepResult = _step(slot)
		if wait.code != Types.Code.NOT_SYNCHRONIZED or wait.frame_before != 0 or wait.frame_after != 0 or _games[slot].frame != 0:
			return false
	for tick: int in 500:
		for slot: int in 2:
			var step: Driver.StepResult = _step(slot)
			if step.code not in [Types.Code.NOT_SYNCHRONIZED, Types.Code.OK, Types.Code.PREDICTION_STALL] or not _exchange(slot):
				return false
		if _drivers[0].status().confirmed_frame >= 4 and _drivers[1].status().confirmed_frame >= 4:
			return true
		OS.delay_msec(2)
	return false


func _liveness() -> bool:
	if not _start(2) or not _sync():
		return false
	print("Native P2P case: synchronization")
	var driver: Driver = _drivers[0]
	if not driver.native_interrupted_endpoints().is_empty() or driver.native_terminal_endpoint() != 0:
		return false
	var deadline: int = Time.get_ticks_msec() + 1500
	while driver.native_interrupted_endpoints().is_empty() and Time.get_ticks_msec() < deadline:
		if _step(0).code not in [Types.Code.OK, Types.Code.PREDICTION_STALL]:
			return false
		driver.drain_native_packets()
		OS.delay_msec(2)
	if driver.native_interrupted_endpoints() != PackedInt32Array([7]) or driver.native_terminal_endpoint() != 0:
		return false
	var confirmed: int = driver.status().confirmed_frame
	for tick: int in 400:
		for slot: int in 2:
			if _step(slot).code not in [Types.Code.OK, Types.Code.PREDICTION_STALL] or not _exchange(slot):
				return false
		if driver.native_interrupted_endpoints().is_empty() and driver.status().confirmed_frame > confirmed:
			break
		OS.delay_msec(2)
	if not driver.native_interrupted_endpoints().is_empty() or driver.status().confirmed_frame <= confirmed:
		return false
	print("Native P2P case: interruption_and_resume")
	return _expect_terminal(Types.Code.PROTOCOL_FAILED, "disconnected", 7, 3500)


func _desync() -> bool:
	if not _start(2, true) or not _sync():
		return false
	for tick: int in 500:
		for slot: int in 2:
			var step: Driver.StepResult = _step(slot)
			if step.code == Types.Code.DESYNC:
				if not _stopped(slot, step, Types.Code.DESYNC, "desync", 0):
					return false
				print("Native P2P case: desync")
				return true
			if step.code not in [Types.Code.OK, Types.Code.PREDICTION_STALL, Types.Code.NOT_SYNCHRONIZED] or not _exchange(slot):
				return false
		OS.delay_msec(2)
	return false


func _sync_timeout() -> bool:
	var started: int = Time.get_ticks_msec()
	if not _start(1):
		return false
	var wait: Driver.StepResult = _step(0)
	if wait.code != Types.Code.NOT_SYNCHRONIZED or wait.frame_before != 0 or wait.frame_after != 0 or _games[0].frame != 0:
		return false
	return _expect_terminal(Types.Code.PROTOCOL_FAILED, "sync_timeout", 0, SYNC_TIMEOUT_MS + 3000, started + SYNC_TIMEOUT_MS)


func _expect_terminal(code: int, detail: String, endpoint: int, timeout: int, earliest_sync_timeout: int = -1) -> bool:
	var deadline: int = Time.get_ticks_msec() + timeout
	while Time.get_ticks_msec() < deadline:
		var step: Driver.StepResult = _step(0)
		if step.code == code:
			if Time.get_ticks_msec() < earliest_sync_timeout or not _stopped(0, step, code, detail, endpoint):
				return false
			print("Native P2P case: %s" % detail)
			return true
		if earliest_sync_timeout >= 0:
			if step.code != Types.Code.NOT_SYNCHRONIZED or step.frame_after != 0 or _games[0].frame != 0:
				return false
		elif step.code not in [Types.Code.OK, Types.Code.PREDICTION_STALL]:
			return false
		_drivers[0].drain_native_packets()
		OS.delay_msec(5)
	return false


func _stopped(slot: int, step: Driver.StepResult, code: int, detail: String, endpoint: int) -> bool:
	var driver: Driver = _drivers[slot]
	var status: Types.Status = driver.status()
	if step.reason != code or step.frame_after != step.frame_before or step.failure_frame != step.frame_before or status.lifecycle != Types.Lifecycle.TERMINATED:
		return false
	if not _terminal_observation(slot, step.frame_after, detail, endpoint):
		return false
	var retry: Driver.StepResult = _step(slot)
	return (
		retry.code == Types.Code.TERMINATED and retry.reason == code and retry.frame_after == step.frame_after and _terminal_observation(slot, step.frame_after, detail, endpoint)
	)


func _terminal_observation(slot: int, frame: int, detail: String, endpoint: int) -> bool:
	var driver: Driver = _drivers[slot]
	return (
		_games[slot].frame == frame and driver.native_terminal_detail() == detail and driver.native_terminal_endpoint() == endpoint
		and driver.native_interrupted_endpoints().is_empty() and driver.drain_native_packets().is_empty()
	)
