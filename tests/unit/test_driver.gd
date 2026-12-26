extends RefCounted

# Value: protects=driver request parity and callback failure; fails_when=driver reorders or resumes failed batches; why_new=expert engine lacks driver coverage; seam=none
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")


class AcknowledgementCountingSession:
	extends Session
	var acknowledgements: Array[Types.Result] = []


	func complete_request(batch_id: int, request_id: int, callback_ok: bool, checksum: PackedByteArray = PackedByteArray()) -> Types.Result:
		var result: Types.Result = super.complete_request(batch_id, request_id, callback_ok, checksum)
		acknowledgements.append(result)
		return result


class EndNotificationInputSession:
	extends Session
	var inject_on_end: bool = true


	func _end_driver_notification() -> void:
		super._end_driver_notification()
		if inject_on_end:
			inject_on_end = false
			receive_input(1, 0, PackedByteArray([0]))


class DispatchCountingSession:
	extends Session
	var polls: int = 0
	var submissions: int = 0


	func poll(now_us: int) -> Types.Result:
		polls += 1
		return super.poll(now_us)


	func submit_local_input(player: int, sample_frame: int, bytes: PackedByteArray) -> Types.Result:
		submissions += 1
		return super.submit_local_input(player, sample_frame, bytes)


class Game:
	extends RefCounted
	var value: int = 0
	var trace: PackedStringArray = PackedStringArray()
	var snapshots: Array[PackedByteArray] = []
	var fail_kind: int = -1
	var driver: RefCounted
	var callback_session: RefCounted
	var reentry_codes: PackedInt32Array = PackedInt32Array()
	var retained_inputs: RefCounted
	var terminating_session: RefCounted
	var terminating_config: RefCounted
	var terminating_kind: int = Types.Kind.SAVE
	var termination_codes: PackedInt32Array = PackedInt32Array()
	var trace_session: RefCounted
	var trace_reports: Array[Dictionary] = []
	var _restore_bytes: PackedByteArray = PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0])


	func _reenter() -> void:
		if terminating_session != null and trace[trace.size() - 1].begins_with(["save", "load", "advance"][terminating_kind]):
			terminating_session.terminate()
			termination_codes.append(terminating_session.configure(terminating_config))
			termination_codes.append(terminating_session.poll(0).code)
			termination_codes.append(terminating_session.submit_local_input(0, 0, PackedByteArray([0])).code)
			termination_codes.append(terminating_session.receive_input(1, 0, PackedByteArray([0])).code)
			termination_codes.append(terminating_session.begin_advance().code)
			termination_codes.append(terminating_session.complete_request(0, 0, true).code)
		if callback_session != null:
			reentry_codes.append(callback_session.complete_request(1, 0, true, _checksum_bytes()).code)
		if driver != null:
			var inputs: Array[Driver.LocalInput] = []
			reentry_codes.append(driver.step(0, inputs).code)
			reentry_codes.append(driver.configure(null, null))


	func _checksum_bytes() -> PackedByteArray:
		var checksum: PackedByteArray = PackedByteArray()
		checksum.resize(16)
		return checksum


	func save_state(frame: int, writer: RefCounted) -> Driver.SaveResult:
		trace.append("save:%d" % frame)
		if trace_session != null:
			trace_reports.append(trace_session.call("diagnostic_trace"))
		_reenter()
		if terminating_session != null and terminating_session.status().lifecycle == Types.Lifecycle.TERMINATED:
			return Driver.SaveResult.new(false)
		var bytes: PackedByteArray = PackedByteArray()
		bytes.resize(8)
		bytes.encode_s64(0, value)
		writer.write_bytes(bytes)
		snapshots.append(bytes.duplicate())
		var checksum: PackedByteArray = PackedByteArray()
		checksum.resize(16)
		checksum.encode_s64(0, value)
		return Driver.SaveResult.new(fail_kind != Types.Kind.SAVE, checksum)


	func load_state(frame: int, reader: RefCounted) -> bool:
		trace.append("load:%d" % frame)
		_reenter()
		if terminating_session != null and terminating_session.status().lifecycle == Types.Lifecycle.TERMINATED:
			return false
		if reader.read_into(_restore_bytes) != 0 or not reader.is_complete():
			return false
		value = _restore_bytes.decode_s64(0)
		return fail_kind != Types.Kind.LOAD


	func simulate_frame(frame: int, inputs: Types.FrameInputs) -> bool:
		trace.append("advance:%d" % frame)
		_reenter()
		if terminating_session != null and terminating_session.status().lifecycle == Types.Lifecycle.TERMINATED:
			return false
		retained_inputs = inputs
		for player: int in range(inputs.size().value):
			var input: Types.InputResult = inputs.read(player)
			value = value * 3 + input.bytes[0] + frame
			input.bytes[0] = 99
		return fail_kind != Types.Kind.ADVANCE


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"parity",
			"reentry",
			"failure",
			"validation",
			"stall",
			"terminate_reconfigure",
			"notifications",
			"input_validation",
			"local_input_admission",
			"missing_samples",
			"input_exhaustion",
			"client_status",
			"unavailable_rollback_snapshot",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"parity":
			_parity(context)
		"reentry":
			_reentry(context)
		"failure":
			_failure(context)
		"validation":
			_validation(context)
		"stall":
			_stall(context)
		"terminate_reconfigure":
			_terminate_reconfigure(context)
		"notifications":
			_notifications(context)
		"input_validation":
			_input_validation(context)
		"local_input_admission":
			_local_input_admission(context)
		"missing_samples":
			_missing_samples(context)
		"input_exhaustion":
			_input_exhaustion(context)
		"client_status":
			_client_status(context)
		"unavailable_rollback_snapshot":
			_unavailable_rollback_snapshot(context)
	context.finish()


# Value: protects=rollback failure reports the rejected load boundary; fails_when=stale snapshot drops attribution;
# why_new=callback-failure tests do not exercise preflight; seam=replace only the saved frame tag
func _unavailable_rollback_snapshot(context: RefCounted) -> void:
	for stale: bool in [false, true]:
		var config: Config = Config.new()
		config.local_players = PackedInt32Array([0])
		config.sync_test = false
		config.check_distance = 0
		config.max_snapshot_bytes = 8
		config.storage_budget_bytes = 65536
		var session: Session = Session.new()
		context.equal(session.configure(config), Types.Code.OK, "configure external input session")
		var game: Game = Game.new()
		var driver: Driver = Driver.new(session, game)
		var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, PackedByteArray([0]))]
		context.equal(driver.step(0, samples).code, Types.Code.OK, "advance with predicted remote input")
		context.equal(session.receive_input(1, 0, PackedByteArray([7])).code, Types.Code.OK, "receive differing actual input")
		context.equal(driver.status().pending_rollback_frame, 0, "rollback needs saved boundary zero")
		if stale:
			session._history._slots[0].frame = config.history_slots
		var previous_trace: PackedStringArray = game.trace.duplicate()
		samples[0] = Driver.LocalInput.new(0, 1, PackedByteArray([1]))
		var result: Driver.StepResult = driver.step(1, samples)
		if not stale:
			context.equal(result.code, Types.Code.OK, "retained snapshot allows correction")
			context.equal(game.trace.slice(previous_trace.size()), PackedStringArray(["load:0", "advance:0", "save:1", "advance:1"]), "ordered correction callbacks")
			context.equal(game.value, 77, "corrected state uses the original and predicted remote input")
			continue
		context.equal(result.code, Types.Code.HISTORY_UNAVAILABLE, "stale snapshot blocks correction")
		context.equal(result.failure_frame, 0, "step reports the required rollback boundary")
		context.equal(result.failure_kind, Types.Kind.LOAD, "step reports the rejected request kind")
		context.equal(game.trace, previous_trace, "preflight fails before any callback")
		context.equal(driver.status().current_frame, 1, "failed correction leaves exposed frame unchanged")
		session.terminate(Types.Code.DESYNC, 2)
		var failure: Types.Status = driver.status()
		context.equal(failure.reason, Types.Code.HISTORY_UNAVAILABLE, "first terminal cause persists")
		context.equal(failure.failure_frame, 0, "failure reports the required rollback boundary")
		context.equal(failure.failure_kind, Types.Kind.LOAD, "failure reports the rejected request kind")


func _session(session: Session = null) -> Session:
	var config: RefCounted = Config.new()
	config.max_snapshot_bytes = 8
	config.storage_budget_bytes = 65536
	config.max_prediction_frames = 2
	config.history_slots = 3
	if session == null:
		session = Session.new()
	session.configure(config)
	return session


func _samples(frame: int) -> Array[Driver.LocalInput]:
	var result: Array[Driver.LocalInput] = []
	for player: int in range(2):
		result.append(Driver.LocalInput.new(player, frame, PackedByteArray([(frame + player) % 5])))
	return result


func _expert_step(session: RefCounted, game: Game, frame: int) -> int:
	session.poll(frame)
	for sample: Driver.LocalInput in _samples(frame):
		session.submit_local_input(sample.player, sample.sample_frame, sample.bytes)
	var advance: Types.Result = session.begin_advance()
	var code: int = advance.code
	while advance.batch != null:
		var request: Types.Request = advance.batch.next_request()
		if request == null:
			break
		var ok: bool = true
		var checksum: PackedByteArray = PackedByteArray()
		match request.kind:
			Types.Kind.SAVE:
				var saved: Driver.SaveResult = game.save_state(request.frame, request.writer)
				ok = saved.ok
				checksum = saved.checksum
			Types.Kind.LOAD:
				ok = game.load_state(request.frame, request.reader)
			Types.Kind.ADVANCE:
				ok = game.simulate_frame(request.frame, request.inputs)
		code = session.complete_request(request.batch_id, request.request_id, ok, checksum).code
	return code


func _parity(context: RefCounted) -> void:
	var driver_session: Session = _session()
	var expert_session: AcknowledgementCountingSession = AcknowledgementCountingSession.new()
	_session(expert_session)
	var driver_game: Game = Game.new()
	var expert_game: Game = Game.new()
	var driver: RefCounted = Driver.new(driver_session, driver_game)
	for frame: int in range(14):
		var result: RefCounted = driver.step(frame, _samples(frame))
		context.equal(result.code, _expert_step(expert_session, expert_game, frame), "expert outcome")
		context.equal(result.frame_before, frame, "before")
		context.equal(result.frame_after, frame + 1, "one new frame")
		context.equal(driver_game.trace, expert_game.trace, "ordered callbacks")
		context.equal(driver_game.value, expert_game.value, "canonical state")
		context.equal(driver_game.snapshots.size(), expert_game.snapshots.size(), "save count")
		for index: int in range(driver_game.snapshots.size()):
			context.bytes_equal(driver_game.snapshots[index], expert_game.snapshots[index], frame, "canonical snapshots")
		context.equal(driver_game.retained_inputs.read(0).code, Types.Code.EXPIRED_VIEW, "view expires")
	context.equal("load:1" in driver_game.trace, true, "rewind exercised")
	var expert_results: Array[Types.Result] = expert_session.acknowledgements
	context.equal(expert_results.size(), expert_game.trace.size(), "expert receives one owned result per callback")
	context.equal(expert_results[0] == expert_results[-1], false, "expert acknowledgements have distinct identities")
	var custom_session: AcknowledgementCountingSession = AcknowledgementCountingSession.new()
	_session(custom_session)
	var custom_driver: Driver = Driver.new(custom_session, Game.new())
	var custom_step: Driver.StepResult = custom_driver.step(0, _samples(0))
	context.equal(custom_step.frame_after, 1, "a custom session can drive the first frame")
	context.equal(custom_session.acknowledgements.size(), 2, "a custom session receives each public acknowledgement")
	var dispatch_session: DispatchCountingSession = DispatchCountingSession.new()
	_session(dispatch_session)
	var dispatch_driver: Driver = Driver.new(dispatch_session, Game.new())
	context.equal(dispatch_driver.step(0, _samples(0)).code, Types.Code.OK, "a custom session still drives through public overrides")
	context.equal(dispatch_session.polls, 1, "driver calls the public poll override")
	context.equal(dispatch_session.submissions, 2, "driver calls the public sample override")


func _reentry(context: RefCounted) -> void:
	var game: Game = Game.new()
	var driver: RefCounted = Driver.new(_session(), game)
	game.driver = driver
	game.callback_session = driver._session
	for frame: int in range(5):
		context.equal(driver.step(frame, _samples(frame)).code, Types.Code.OK, "outer step")
	for code: int in game.reentry_codes:
		context.equal(code, Types.Code.BUSY, "recursive call refused")
	game.driver = null


func _failure(context: RefCounted) -> void:
	for kind: int in [Types.Kind.SAVE, Types.Kind.LOAD, Types.Kind.ADVANCE]:
		var session: RefCounted = _session()
		var game: Game = Game.new()
		var driver: RefCounted = Driver.new(session, game)
		var frame: int = 0
		if kind == Types.Kind.LOAD:
			for setup_frame: int in range(3):
				driver.step(setup_frame, _samples(setup_frame))
			frame = 3
		game.fail_kind = kind
		var count_before: int = game.trace.size()
		context.equal(driver.step(frame, _samples(frame)).code, Types.Code.CALLBACK_FAILED, "callback failure")
		context.equal(session.status().failure_kind, kind, "failure kind")
		context.equal(session.status().current_frame, frame, "failed frame not published")
		var count_failed: int = game.trace.size()
		context.equal(count_failed - count_before, 2 if kind == Types.Kind.ADVANCE else 1, "later callbacks skipped")
		context.equal(driver.step(frame, _samples(frame)).code, Types.Code.TERMINATED, "final termination")
		context.equal(game.trace.size(), count_failed, "no retry callbacks")


func _validation(context: RefCounted) -> void:
	var driver: RefCounted = Driver.new()
	context.equal(driver.step(0, _samples(0)).code, Types.Code.NOT_CONFIGURED, "unconfigured")
	context.equal(driver.configure(_session(), RefCounted.new()), Types.Code.INVALID_CONFIGURATION, "game contract")
	var session: RefCounted = _session()
	context.equal(driver.configure(session, Game.new()), Types.Code.OK, "configure")
	var missing: Array[Driver.LocalInput] = []
	context.equal(driver.step(0, missing).code, Types.Code.MISSING_LOCAL_INPUT, "missing local input")
	context.equal(driver.step(-1, _samples(0)).code, Types.Code.INVALID_TIME, "invalid time")
	var source: PackedByteArray = PackedByteArray([3])
	var owned: Driver.LocalInput = Driver.LocalInput.new(0, 0, source)
	source[0] = 99
	context.equal(owned.bytes[0], 3, "owned local sample")
	var samples: Array[Driver.LocalInput] = [owned, Driver.LocalInput.new(1, 0, PackedByteArray([1]))]
	context.equal(driver.step(0, samples).code, Types.Code.OK, "retry after missing sample")


# Value: protects=driver recovery-only batches preserve frame and local sample; fails_when=stall is treated as success; why_new=sync-test parity never stalls; seam=none
func _stall(context: RefCounted) -> void:
	var config: RefCounted = Config.new()
	config.sync_test = false
	config.local_players = PackedInt32Array([0])
	config.check_distance = 0
	config.max_prediction_frames = 2
	config.history_slots = 3
	config.max_snapshot_bytes = 8
	config.storage_budget_bytes = 65536
	var session: RefCounted = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "external-input session")
	var game: Game = Game.new()
	var driver: RefCounted = Driver.new(session, game)
	var notices: Array[PackedInt32Array] = []
	driver.step_completed.connect(
		func(code: int, before: int, after: int) -> void:
			notices.append(PackedInt32Array([code, before, after])),
	)
	for frame: int in range(2):
		var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, frame, PackedByteArray([1]))]
		context.equal(driver.step(frame, samples).code, Types.Code.OK, "predict")
	var stalled_sample: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 2, PackedByteArray([2]))]
	var count: int = game.trace.size()
	var stalled: RefCounted = driver.step(2, stalled_sample)
	context.equal(stalled.code, Types.Code.PREDICTION_STALL, "prediction boundary")
	context.equal(stalled.frame_after, 2, "stall keeps frame")
	context.equal(game.trace.size(), count, "immediate stall no callback")
	context.equal(notices[-1], PackedInt32Array([Types.Code.PREDICTION_STALL, 2, 2]), "immediate stall notification")
	context.equal(session.receive_input(1, 0, PackedByteArray([7])).code, Types.Code.OK, "mismatch")
	var recovered: RefCounted = driver.step(3, stalled_sample)
	context.equal(recovered.code, Types.Code.PREDICTION_STALL, "recovery-only outcome")
	context.equal(recovered.frame_after, 2, "recovery keeps frame")
	context.equal(game.trace[count], "load:0", "recovery starts with load")
	context.equal(game.trace[game.trace.size() - 1], "advance:1", "recovery stops before stalled new frame")
	context.equal(notices[-1], PackedInt32Array([Types.Code.PREDICTION_STALL, 2, 2]), "repair-only completion notification")
	context.equal(notices.size(), 4, "one signal for whole recovery batch")
	context.equal(session.receive_input(1, 1, PackedByteArray([7])).code, Types.Code.OK, "confirmation permits retry")
	var resumed: RefCounted = driver.step(4, stalled_sample)
	context.equal(resumed.code, Types.Code.OK, "stalled sample survives")
	context.equal(resumed.frame_before, 2, "retry frame before")
	context.equal(resumed.frame_after, 3, "retry one new frame")


# Value: protects=callback lock survives terminate; fails_when=terminate opens reconfigure inside callback; why_new=batch guard alone disappears; seam=none
func _terminate_reconfigure(context: RefCounted) -> void:
	for kind: int in [Types.Kind.SAVE, Types.Kind.LOAD, Types.Kind.ADVANCE]:
		var session: RefCounted = _session()
		var game: Game = Game.new()
		var config: RefCounted = Config.new()
		config.max_snapshot_bytes = 8
		config.storage_budget_bytes = 65536
		var driver: RefCounted = Driver.new(session, game)
		var frame: int = 0
		if kind == Types.Kind.LOAD:
			for setup_frame: int in range(3):
				driver.step(setup_frame, _samples(setup_frame))
			frame = 3
		game.terminating_session = session
		game.terminating_config = config
		game.terminating_kind = kind
		var count: int = game.trace.size()
		context.equal(driver.step(frame, _samples(frame)).code, Types.Code.TERMINATED, "callback termination remains final")
		for code: int in game.termination_codes:
			context.equal(code, Types.Code.BUSY, "session busy throughout callback after termination")
		context.equal(session.status().lifecycle, Types.Lifecycle.TERMINATED, "configuration was not replaced")
		context.equal(session.status().current_frame, frame, "no replacement-frame exposure")
		context.equal(game.trace.size() - count, 2 if kind == Types.Kind.ADVANCE else 1, "later callbacks skipped")
		context.equal(session.configure(config), Types.Code.OK, "callback lock released after return")


# Value: protects=notification sees completed state and cannot recurse; fails_when=emit is early or unguarded; why_new=callback tests run inside requests; seam=none
func _notifications(context: RefCounted) -> void:
	var game: Game = Game.new()
	var session: RefCounted = _session()
	var driver: RefCounted = Driver.new(session, game)
	context.equal(driver.has_signal("step_completed"), true, "typed completion notification exists")
	if not driver.has_signal("step_completed"):
		return
	var notices: Array[PackedInt32Array] = []
	var driver_ref: WeakRef = weakref(driver)
	driver.connect(
		"step_completed",
		func(code: int, before: int, after: int) -> void:
			var current_driver: RefCounted = driver_ref.get_ref()
			notices.append(PackedInt32Array([code, before, after]))
			context.equal(session.status().current_frame, after, "published final frame")
			context.equal(session.drain_events().size(), 0, "events already drained")
			if game.retained_inputs != null:
				context.equal(game.retained_inputs.read(0).code, Types.Code.EXPIRED_VIEW, "request views expired before notification")
			var empty: Array[Driver.LocalInput] = []
			context.equal(current_driver.step(0, empty).code, Types.Code.BUSY, "notification cannot advance recursively")
			context.equal(current_driver.configure(session, game), Types.Code.BUSY, "notification cannot replace callbacks"),
	)
	for frame: int in range(5):
		var result: Driver.StepResult = driver.step(frame, _samples(frame))
		context.equal(notices.size(), frame + 1, "one notice per outer step including rewinds")
		context.equal(notices[-1], PackedInt32Array([result.code, frame, frame + 1]), "notice matches returned result")
	context.equal("load:1" in game.trace, true, "notification follows actual rollback")
	game.fail_kind = Types.Kind.ADVANCE
	context.equal(driver.step(5, _samples(5)).code, Types.Code.CALLBACK_FAILED, "explicit callback failure")
	context.equal(notices[-1], PackedInt32Array([Types.Code.CALLBACK_FAILED, 5, 5]), "failed batch has final notification")
	context.equal(notices.size(), 6, "failure only once")
	context.equal(driver.configure(_session(), Game.new()), Types.Code.OK, "guard released after notification")
	var busy_session: RefCounted = _session()
	var busy_driver: RefCounted = Driver.new(busy_session, Game.new())
	var busy_notices: Array[int] = []
	busy_driver.step_completed.connect(
		func(code: int, _before: int, _after: int) -> void:
			busy_notices.append(code),
	)
	for sample: Driver.LocalInput in _samples(0):
		busy_session.submit_local_input(sample.player, sample.sample_frame, sample.bytes)
	context.equal(busy_session.begin_advance().code, Types.Code.READY, "expert owns open batch")
	context.equal(busy_driver.step(0, _samples(0)).code, Types.Code.BUSY, "external batch rejects driver")
	context.equal(busy_notices.size(), 0, "no completion for someone else's batch")
	busy_session.terminate()
	var notification_session: EndNotificationInputSession = EndNotificationInputSession.new()
	var notification_config: Config = Config.new()
	notification_config.sync_test = false
	notification_config.local_players = PackedInt32Array([0])
	notification_config.check_distance = 0
	notification_config.max_prediction_frames = 2
	notification_config.queue_capacity = 6
	notification_config.history_slots = 3
	notification_config.max_snapshot_bytes = 8
	notification_config.storage_budget_bytes = 65536
	context.equal(notification_session.configure(notification_config), Types.Code.OK, "post-notification session configured")
	var notification_driver: Driver = Driver.new(notification_session, Game.new())
	context.equal(notification_driver.step(0, [Driver.LocalInput.new(0, 0, PackedByteArray([1]))]).code, Types.Code.OK, "step completes before notification delivery")
	context.equal(notification_session.received_frames()[1], 0, "notification handler delivered remote input")
	context.equal(notification_session._exposed_confirmed_high_water, 0, "post-notification confirmation is exposed")


# Value: protects=rejected driver sample lists permit corrected retries; fails_when=valid prefix commits before invalid tail; why_new=validation covers one sample only; seam=none
func _input_validation(context: RefCounted) -> void:
	var malformed: Array[Driver.LocalInput] = [
		null,
		Driver.LocalInput.new(2, 0, PackedByteArray([1])),
		Driver.LocalInput.new(1, 1, PackedByteArray([1])),
		Driver.LocalInput.new(1, 0, PackedByteArray([1, 2])),
		Driver.LocalInput.new(0, 0, PackedByteArray([2])),
	]
	var codes: PackedInt32Array = PackedInt32Array(
		[Types.Code.INVALID_CONFIGURATION, Types.Code.INVALID_PLAYER, Types.Code.INVALID_FRAME, Types.Code.INPUT_WIDTH, Types.Code.INPUT_ALREADY_SUBMITTED]
	)
	for index: int in range(malformed.size()):
		var session: RefCounted = _session()
		var game: Game = Game.new()
		var driver: RefCounted = Driver.new(session, game)
		var rejected: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, PackedByteArray([1])), malformed[index]]
		context.equal(driver.step(0, rejected).code, codes[index], "invalid tail rejected")
		context.equal(session.scheduled_local_input(0).code, Types.Code.MISSING_LOCAL_INPUT, "rejected prefix was not retained")
		context.equal(session.received_frames(), PackedInt64Array([-1, -1]), "rejected list leaves receipt bank unchanged")
		context.equal(game.trace.size(), 0, "invalid list never invokes game")
		var repaired: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, PackedByteArray([3])), Driver.LocalInput.new(1, 0, PackedByteArray([4]))]
		context.equal(driver.step(0, repaired).code, Types.Code.OK, "corrected retry accepts fresh sample")
		context.equal(game.value, 13, "simulation uses corrected samples")
	var session: RefCounted = _session()
	var game: Game = Game.new()
	var driver: RefCounted = Driver.new(session, game)
	context.equal(session.submit_local_input(0, 0, PackedByteArray([2])).code, Types.Code.OK, "expert retained sample")
	context.equal(session.submit_local_input(0, 0, PackedByteArray([3])).value, -1, "conflicting expert retry keeps rejected scheduled-frame sentinel")
	var conflicting: Array[Driver.LocalInput] = [Driver.LocalInput.new(1, 0, PackedByteArray([1])), Driver.LocalInput.new(0, 0, PackedByteArray([3]))]
	context.equal(driver.step(0, conflicting).code, Types.Code.INPUT_ALREADY_SUBMITTED, "conflict with retained expert sample")
	context.equal(session.scheduled_local_input(1).code, Types.Code.MISSING_LOCAL_INPUT, "conflict rejects valid prefix")
	context.bytes_equal(session.scheduled_local_input(0).bytes, PackedByteArray([2]), 0, "expert sample preserved")
	var repeated: Array[Driver.LocalInput] = [
		Driver.LocalInput.new(0, 0, PackedByteArray([2])),
		Driver.LocalInput.new(0, 0, PackedByteArray([2])),
		Driver.LocalInput.new(1, 0, PackedByteArray([4])),
	]
	context.equal(driver.step(0, repeated).code, Types.Code.OK, "identical duplicates and expert sample remain idempotent")
	context.equal(game.value, 10, "accepted list uses retained sample")

	# Duplicate list length must not change acceptance or prevent servicing a complete input frame.
	var many: Array[Driver.LocalInput] = []
	var duplicate: Driver.LocalInput = Driver.LocalInput.new(0, 1, PackedByteArray([2]))
	for index: int in range(10000):
		many.append(duplicate)
	many.append(Driver.LocalInput.new(1, 1, PackedByteArray([4])))
	context.equal(driver.step(1, many).code, Types.Code.OK, "large identical duplicate list accepted")
	context.equal(session.status().current_frame, 2, "large list advances only one frame")
	context.equal(game.value, 104, "large list applies each player's input once")


# Value: protects=pinned local-input metadata, sparse slots and release; fails_when=remote/frame/width/conflict or release guards skip; why_new=#13 audit; seam=none
func _local_input_admission(context: RefCounted) -> void:
	var config: Config = Config.new()
	config.player_count = 3
	config.local_players = PackedInt32Array([2])
	config.sync_test = false
	config.check_distance = 0
	config.max_prediction_frames = 2
	config.input_width = 2
	config.neutral_input = PackedByteArray([0, 0])
	config.max_snapshot_bytes = 8
	config.storage_budget_bytes = 65536
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "sparse local session configures")
	var fresh: Session = Session.new()
	context.equal(fresh.validate_local_input(0, 0, PackedByteArray([0, 0])), Types.Code.NOT_CONFIGURED, "validate needs configuration")
	context.equal(fresh.submit_local_input(0, 0, PackedByteArray([0, 0])).code, Types.Code.NOT_CONFIGURED, "submit needs configuration")
	context.equal(fresh.scheduled_local_input(0).code, Types.Code.NOT_CONFIGURED, "scheduled needs configuration")
	var rows: Array[Dictionary] = [
		{ "player": -1, "frame": 0, "bytes": PackedByteArray([1, 2]), "code": Types.Code.INVALID_PLAYER, "label": "negative player" },
		{ "player": 0, "frame": 0, "bytes": PackedByteArray([1, 2]), "code": Types.Code.INVALID_PLAYER, "label": "remote player zero" },
		{ "player": 1, "frame": 0, "bytes": PackedByteArray([1, 2]), "code": Types.Code.INVALID_PLAYER, "label": "remote player one" },
		{ "player": 3, "frame": 0, "bytes": PackedByteArray([1, 2]), "code": Types.Code.INVALID_PLAYER, "label": "player beyond the roster" },
		{ "player": 2, "frame": -1, "bytes": PackedByteArray([1, 2]), "code": Types.Code.INVALID_FRAME, "label": "negative sample frame" },
		{ "player": 2, "frame": 1, "bytes": PackedByteArray([1, 2]), "code": Types.Code.INVALID_FRAME, "label": "future sample frame" },
		{ "player": 2, "frame": 0, "bytes": PackedByteArray([1]), "code": Types.Code.INPUT_WIDTH, "label": "short sample" },
		{ "player": 2, "frame": 0, "bytes": PackedByteArray([1, 2, 3]), "code": Types.Code.INPUT_WIDTH, "label": "long sample" },
		{ "player": 2, "frame": 0, "bytes": PackedByteArray([1, 2]), "code": Types.Code.OK, "label": "valid sparse sample" },
	]
	for row: Dictionary in rows:
		context.equal(session.validate_local_input(int(row["player"]), int(row["frame"]), row["bytes"]), int(row["code"]), "validate %s" % str(row["label"]))
	for row: Dictionary in rows:
		if int(row["code"]) == Types.Code.OK:
			continue
		context.equal(session.submit_local_input(int(row["player"]), int(row["frame"]), row["bytes"]).code, int(row["code"]), "submit %s" % str(row["label"]))
	context.equal(session.scheduled_local_input(2).code, Types.Code.MISSING_LOCAL_INPUT, "refused submissions stage nothing")
	context.equal(session.scheduled_local_input(0).code, Types.Code.INVALID_PLAYER, "remote slot has no scheduled sample")
	context.equal(session.scheduled_local_input(3).code, Types.Code.INVALID_PLAYER, "invalid slot has no scheduled sample")
	context.equal(session.begin_advance().code, Types.Code.MISSING_LOCAL_INPUT, "advance requires the local sample")
	context.equal(session.status().current_frame, 0, "missing input does not advance")
	var valid: PackedByteArray = PackedByteArray([1, 2])
	var submitted: Types.Result = session.submit_local_input(2, 0, valid)
	context.equal(submitted.code, Types.Code.OK, "valid sparse sample submits")
	context.equal(submitted.value, 0, "submitted value is the scheduled frame")
	var repeated: Types.Result = session.submit_local_input(2, 0, valid)
	context.equal(repeated.code, Types.Code.OK, "identical repeat is idempotent")
	context.equal(repeated.value, 0, "identical repeat keeps the scheduled frame")
	var conflict: Types.Result = session.submit_local_input(2, 0, PackedByteArray([9, 9]))
	context.equal(conflict.code, Types.Code.INPUT_ALREADY_SUBMITTED, "conflicting repeat is rejected")
	context.equal(conflict.value, -1, "conflicting repeat has no scheduled frame")
	context.equal(session.validate_local_input(2, 0, valid), Types.Code.OK, "identical repeat remains valid")
	context.equal(session.validate_local_input(2, 0, PackedByteArray([9, 9])), Types.Code.INPUT_ALREADY_SUBMITTED, "conflicting repeat is invalid")
	context.equal(session.submit_local_input(2, 0, PackedByteArray([9, 9, 9])).code, Types.Code.INPUT_WIDTH, "width precedes the retained conflict")
	context.bytes_equal(session.scheduled_local_input(2).bytes, valid, 0, "width refusal keeps the staged bytes")
	context.equal(session.submit_local_input(2, 1, valid).code, Types.Code.INVALID_FRAME, "frame check precedes the retained conflict")
	context.equal(session.received_frames(), PackedInt64Array([-1, -1, 0]), "staged sparse sample records its receipt")
	var scheduled: Types.InputResult = session.scheduled_local_input(2)
	context.equal(scheduled.code, Types.Code.OK, "scheduled sample is readable")
	context.equal(scheduled.frame, 0, "scheduled frame includes the configured delay")
	context.equal(scheduled.status, Queue.Status.CONFIRMED, "scheduled sample reports the confirmed status")
	context.bytes_equal(scheduled.bytes, valid, 0, "scheduled bytes preserve the sparse slot input")
	scheduled.bytes[0] = 42
	context.bytes_equal(session.scheduled_local_input(2).bytes, valid, 0, "scheduled reads own their bytes")
	context.equal(session.begin_recovery().code, Types.Code.OK, "idle recovery succeeds")
	context.bytes_equal(session.scheduled_local_input(2).bytes, valid, 0, "recovery preserves the staged sample")
	# A two-local session proves the complete-set gate, packing order and release together.
	var pair_config: Config = Config.new()
	pair_config.player_count = 3
	pair_config.local_players = PackedInt32Array([0, 2])
	pair_config.sync_test = false
	pair_config.check_distance = 0
	pair_config.max_prediction_frames = 2
	pair_config.input_width = 2
	pair_config.neutral_input = PackedByteArray([0, 0])
	pair_config.max_snapshot_bytes = 8
	pair_config.storage_budget_bytes = 65536
	var pair: Session = Session.new()
	context.equal(pair.configure(pair_config), Types.Code.OK, "two-local session configures")
	var precedence: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, PackedByteArray([1, 1])), Driver.LocalInput.new(2, 0, PackedByteArray([9]))]
	var precedence_game: Game = Game.new()
	var precedence_driver: Driver = Driver.new(pair, precedence_game)
	context.equal(precedence_driver.step(0, precedence).code, Types.Code.INPUT_WIDTH, "sample metadata rejects before staging the prefix")
	context.equal(precedence_game.trace.size(), 0, "metadata refusal invokes no callback")
	context.equal(pair.received_frames(), PackedInt64Array([-1, -1, -1]), "metadata refusal stages nothing")
	context.equal(pair.scheduled_local_input(0).code, Types.Code.MISSING_LOCAL_INPUT, "metadata refusal keeps slot zero empty")
	context.equal(pair.scheduled_local_input(2).code, Types.Code.MISSING_LOCAL_INPUT, "metadata refusal keeps slot two empty")
	var missing_metadata: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, PackedByteArray([1]))]
	context.equal(precedence_driver.step(0, missing_metadata).code, Types.Code.INPUT_WIDTH, "sample metadata precedes a missing slot")
	context.equal(pair.received_frames(), PackedInt64Array([-1, -1, -1]), "missing-slot metadata refusal stages nothing")
	context.equal(pair.scheduled_local_input(2).code, Types.Code.MISSING_LOCAL_INPUT, "missing-slot metadata refusal keeps slot two empty")
	context.equal(pair.submit_local_input(0, 0, PackedByteArray([1, 1])).code, Types.Code.OK, "first local sample stages")
	var incomplete: Types.Result = pair.begin_advance()
	context.equal(incomplete.code, Types.Code.MISSING_LOCAL_INPUT, "both local slots are required")
	context.equal(incomplete.batch, null, "missing input opens no batch")
	context.equal(pair.status().current_frame, 0, "missing second slot does not advance")
	context.bytes_equal(pair.scheduled_local_input(0).bytes, PackedByteArray([1, 1]), 0, "first sample survives the missing slot")
	context.equal(pair.submit_local_input(2, 0, PackedByteArray([3, 3])).code, Types.Code.OK, "second local sample stages")
	var opened: Types.Result = pair.begin_advance()
	context.equal(opened.code, Types.Code.READY, "complete local set opens the advance")
	context.equal(opened.batch != null, true, "ready advance exposes its batch")
	context.equal(pair.submit_local_input(0, 1, PackedByteArray([4, 4])).code, Types.Code.BUSY, "open batch rejects new samples")
	context.equal(pair.validate_local_input(0, 0, PackedByteArray([1, 1])), Types.Code.BUSY, "open batch rejects validation")
	context.bytes_equal(pair.scheduled_local_input(0).bytes, PackedByteArray([1, 1]), 0, "open batch keeps the staged sample readable")
	var save_request: Types.Request = opened.batch.next_request()
	context.equal(save_request != null, true, "advance plans a save")
	if save_request == null:
		return
	context.equal(save_request.kind, Types.Kind.SAVE, "save is the first request")
	var checksum: PackedByteArray = PackedByteArray()
	checksum.resize(16)
	context.equal(pair.complete_request(save_request.batch_id, save_request.request_id, true, checksum).code, Types.Code.OK, "save completes")
	context.bytes_equal(pair.scheduled_local_input(0).bytes, PackedByteArray([1, 1]), 0, "save does not release the staged sample")
	var advance_request: Types.Request = opened.batch.next_request()
	context.equal(advance_request != null, true, "advance plans a frame")
	if advance_request == null:
		return
	context.equal(advance_request.kind, Types.Kind.ADVANCE, "frame follows the save")
	context.bytes_equal(advance_request.inputs.read(0).bytes, PackedByteArray([1, 1]), 0, "advance packs the first local slot")
	context.bytes_equal(advance_request.inputs.read(1).bytes, PackedByteArray([0, 0]), 0, "advance predicts the remote slot")
	context.bytes_equal(advance_request.inputs.read(2).bytes, PackedByteArray([3, 3]), 0, "advance packs the sparse local slot")
	context.equal(pair.complete_request(advance_request.batch_id, advance_request.request_id, true).code, Types.Code.OK, "advance completes")
	context.equal(opened.batch.next_request(), null, "completed batch is consumed")
	context.equal(pair.status().current_frame, 1, "advance commits one frame")
	context.equal(pair.scheduled_local_input(0).code, Types.Code.MISSING_LOCAL_INPUT, "successful advance releases the first local sample")
	context.equal(pair.scheduled_local_input(2).code, Types.Code.MISSING_LOCAL_INPUT, "successful advance releases the sparse local sample")
	context.equal(pair.received_frames(), PackedInt64Array([0, -1, 0]), "local receipts advance and the remote stays unset")
	context.equal(pair.submit_local_input(0, 1, PackedByteArray([2, 2])).code, Types.Code.OK, "next frame accepts a new sample")
	context.equal(pair.submit_local_input(2, 1, PackedByteArray([4, 4])).code, Types.Code.OK, "next frame accepts the sparse sample")
	context.equal(pair.submit_local_input(0, 0, PackedByteArray([1, 1])).code, Types.Code.INVALID_FRAME, "stale sample frame is refused after advance")
	context.equal(pair.scheduled_local_input(0).bytes, PackedByteArray([2, 2]), "stale refusal keeps the next-frame sample")
	context.equal(pair.received_frames()[0], 1, "stale refusal keeps the next-frame receipt")
	var callback_session: Session = Session.new()
	context.equal(callback_session.configure(pair_config), Types.Code.OK, "callback-failure session configures")
	context.equal(callback_session.submit_local_input(0, 0, PackedByteArray([1, 1])).code, Types.Code.OK, "callback-failure first sample stages")
	context.equal(callback_session.submit_local_input(2, 0, PackedByteArray([3, 3])).code, Types.Code.OK, "callback-failure sparse sample stages")
	var callback_open: Types.Result = callback_session.begin_advance()
	context.equal(callback_open.code, Types.Code.READY, "callback-failure advance opens")
	var callback_save: Types.Request = callback_open.batch.next_request()
	context.equal(callback_save != null and callback_save.kind == Types.Kind.SAVE, true, "callback-failure save is first")
	if callback_save == null:
		return
	context.equal(callback_session.complete_request(callback_save.batch_id, callback_save.request_id, true, checksum).code, Types.Code.OK, "callback-failure save completes")
	var callback_advance: Types.Request = callback_open.batch.next_request()
	context.equal(callback_advance != null and callback_advance.kind == Types.Kind.ADVANCE, true, "callback-failure frame follows the save")
	if callback_advance == null:
		return
	context.equal(
		callback_session.complete_request(callback_advance.batch_id, callback_advance.request_id, false).code,
		Types.Code.CALLBACK_FAILED,
		"failed callback terminates the batch",
	)
	context.equal(callback_session.status().lifecycle, Types.Lifecycle.TERMINATED, "failed callback is terminal")
	context.equal(callback_session.status().current_frame, 0, "failed callback does not advance")
	context.bytes_equal(callback_session.scheduled_local_input(0).bytes, PackedByteArray([1, 1]), 0, "failed callback keeps the first sample")
	context.bytes_equal(callback_session.scheduled_local_input(2).bytes, PackedByteArray([3, 3]), 0, "failed callback keeps the sparse sample")
	var delay_config: Config = Config.new()
	delay_config.player_count = 3
	delay_config.local_players = PackedInt32Array([2])
	delay_config.sync_test = false
	delay_config.check_distance = 0
	delay_config.input_delay = 2
	delay_config.max_prediction_frames = 2
	delay_config.input_width = 1
	delay_config.neutral_input = PackedByteArray([0])
	delay_config.queue_capacity = 8
	delay_config.history_slots = 5
	delay_config.max_snapshot_bytes = 8
	delay_config.storage_budget_bytes = 65536
	var delayed: Session = Session.new()
	context.equal(delayed.configure(delay_config), Types.Code.OK, "delayed session configures")
	var delayed_submit: Types.Result = delayed.submit_local_input(2, 0, PackedByteArray([7]))
	context.equal(delayed_submit.code, Types.Code.OK, "delayed sample submits")
	context.equal(delayed_submit.value, 2, "delayed sample schedules past the current frame")
	var delayed_repeat: Types.Result = delayed.submit_local_input(2, 0, PackedByteArray([7]))
	context.equal(delayed_repeat.code, Types.Code.OK, "delayed identical repeat is idempotent")
	context.equal(delayed_repeat.value, 2, "delayed repeat keeps the scheduled frame")
	context.equal(delayed.scheduled_local_input(2).frame, 2, "delayed scheduled frame includes the delay")
	context.equal(delayed.received_frames(), PackedInt64Array([-1, -1, 2]), "delayed receipt is the scheduled frame")
	var delayed_open: Types.Result = delayed.begin_advance()
	context.equal(delayed_open.code, Types.Code.READY, "delayed local set opens the advance")
	var delayed_save: Types.Request = delayed_open.batch.next_request()
	context.equal(delayed_save != null, true, "delayed advance plans the save")
	if delayed_save == null:
		return
	context.equal(delayed_save.kind, Types.Kind.SAVE, "delayed advance plans the save")
	context.equal(delayed.complete_request(delayed_save.batch_id, delayed_save.request_id, true, checksum).code, Types.Code.OK, "delayed save completes")
	var delayed_advance: Types.Request = delayed_open.batch.next_request()
	context.equal(delayed_advance != null, true, "delayed advance plans the frame")
	if delayed_advance == null:
		return
	context.equal(delayed_advance.kind, Types.Kind.ADVANCE, "delayed advance plans the frame")
	context.bytes_equal(delayed_advance.inputs.read(2).bytes, PackedByteArray([0]), 0, "delayed frame zero uses the neutral row")
	context.equal(delayed.complete_request(delayed_advance.batch_id, delayed_advance.request_id, true).code, Types.Code.OK, "delayed advance completes")
	context.equal(delayed.status().current_frame, 1, "delayed advance commits one frame")
	context.equal(delayed.scheduled_local_input(2).code, Types.Code.MISSING_LOCAL_INPUT, "delayed advance releases the staged sample")
	var delayed_next: Types.Result = delayed.submit_local_input(2, 1, PackedByteArray([8]))
	context.equal(delayed_next.code, Types.Code.OK, "delayed next frame submits")
	context.equal(delayed_next.value, 3, "delayed next frame schedules past the added delay")
	var stall_config: Config = Config.new()
	stall_config.player_count = 2
	stall_config.local_players = PackedInt32Array([0])
	stall_config.sync_test = false
	stall_config.check_distance = 0
	stall_config.max_prediction_frames = 2
	stall_config.queue_capacity = 8
	stall_config.history_slots = 3
	stall_config.max_snapshot_bytes = 8
	stall_config.storage_budget_bytes = 65536
	var stall_session: Session = Session.new()
	context.equal(stall_session.configure(stall_config), Types.Code.OK, "stall session configures")
	var stall_game: Game = Game.new()
	var stall_driver: Driver = Driver.new(stall_session, stall_game)
	for frame: int in range(2):
		context.equal(stall_driver.step(frame, [Driver.LocalInput.new(0, frame, PackedByteArray([1]))]).code, Types.Code.OK, "stall setup advances")
	var stalled: Driver.StepResult = stall_driver.step(2, [Driver.LocalInput.new(0, 2, PackedByteArray([9]))])
	context.equal(stalled.code, Types.Code.PREDICTION_STALL, "third predicted frame stalls")
	context.equal(stall_session.scheduled_local_input(0).code, Types.Code.OK, "stalled sample is retained")
	context.bytes_equal(stall_session.scheduled_local_input(0).bytes, PackedByteArray([9]), 2, "stalled sample keeps its bytes")
	var stall_trace: int = stall_game.trace.size()
	context.equal(stall_driver.step(2, [Driver.LocalInput.new(0, 2, PackedByteArray([7]))]).code, Types.Code.INPUT_ALREADY_SUBMITTED, "stalled conflicting retry is refused")
	context.bytes_equal(stall_session.scheduled_local_input(0).bytes, PackedByteArray([9]), 2, "stalled conflict keeps the original sample")
	context.equal(stall_session.status().current_frame, 2, "stalled conflict keeps the frame")
	context.equal(stall_game.trace.size(), stall_trace, "stalled conflict invokes no callback")


# Value: protects=incomplete-list retries; fails_when=missing slot retains prefix; why_new=metadata tests omit missing slots; seam=existing counter fixture
func _missing_samples(context: RefCounted) -> void:
	for count: int in [2, 4, 8]:
		for missing: int in [0, count - 1]:
			var config: RefCounted = Config.new()
			config.player_count = count
			config.local_players = PackedInt32Array()
			for player: int in range(count):
				config.local_players.append(player)
			config.max_snapshot_bytes = 8
			config.storage_budget_bytes = config.required_storage_bytes()
			var session: RefCounted = Session.new()
			context.equal(session.configure(config), Types.Code.OK, "multi-local configuration")
			var game: Game = Game.new()
			var driver: RefCounted = Driver.new(session, game)
			var incomplete: Array[Driver.LocalInput] = []
			for player: int in range(count):
				if player != missing:
					incomplete.append(Driver.LocalInput.new(player, 0, PackedByteArray([1])))
			context.equal(driver.step(0, incomplete).code, Types.Code.MISSING_LOCAL_INPUT, "incomplete list rejected")
			context.equal(game.trace.size(), 0, "incomplete list never invokes game")
			for player: int in range(count):
				context.equal(session.scheduled_local_input(player).code, Types.Code.MISSING_LOCAL_INPUT, "incomplete list retains no samples")
			var complete: Array[Driver.LocalInput] = []
			var expected: int = 0
			for player: int in range(count):
				complete.append(Driver.LocalInput.new(player, 0, PackedByteArray([player + 2])))
				expected = expected * 3 + player + 2
			context.equal(driver.step(1, complete).code, Types.Code.OK, "corrected list accepts newly sampled input")
			context.equal(game.value, expected, "all corrected inputs simulated")
	# Expert callers can stage a sample separately and omit it from the driver's list.
	var session: RefCounted = _session()
	var game: Game = Game.new()
	var driver: RefCounted = Driver.new(session, game)
	context.equal(session.submit_local_input(0, 0, PackedByteArray([3])).code, Types.Code.OK, "expert staged sample")
	var rest: Array[Driver.LocalInput] = [Driver.LocalInput.new(1, 0, PackedByteArray([4]))]
	context.equal(driver.step(0, rest).code, Types.Code.OK, "expert sample completes driver list")
	context.equal(game.value, 13, "expert and driver samples combined")
	# A rejected empty list must preserve samples already retained through the expert API.
	var mixed_session: RefCounted = _session()
	var mixed_driver: RefCounted = Driver.new(mixed_session, Game.new())
	context.equal(mixed_session.submit_local_input(0, 0, PackedByteArray([3])).code, Types.Code.OK, "partial expert staging")
	var omitted: Array[Driver.LocalInput] = []
	context.equal(mixed_driver.step(0, omitted).code, Types.Code.MISSING_LOCAL_INPUT, "missing sample preserves expert staging")
	context.bytes_equal(mixed_session.scheduled_local_input(0).bytes, PackedByteArray([3]), 0, "expert staged sample unchanged on missing input")
	context.equal(mixed_driver.step(1, rest).code, Types.Code.OK, "expert staged sample remains retryable")
	# Existing counter-boundary fixtures force exhaustion without simulating signed-64 frames.
	for exhausted: String in ["_current", "_batch_id"]:
		var exhausted_session: RefCounted = _session()
		exhausted_session.set(exhausted, 2147483647 if exhausted == "_current" else 9223372036854775807)
		var exhausted_driver: RefCounted = Driver.new(exhausted_session, Game.new())
		context.equal(exhausted_driver.step(0, omitted).code, Types.Code.FRAME_EXHAUSTED, "exhaustion precedes missing local input")
		context.equal(exhausted_session.status().lifecycle, Types.Lifecycle.TERMINATED, "missing input does not mask terminal exhaustion")


# Value: protects=terminal limits before staging; fails_when=input errors mask exhaustion; why_new=empty-list tests skip submission; seam=existing counter fixture
func _input_exhaustion(context: RefCounted) -> void:
	for exhausted: String in ["_current", "_batch_id"]:
		var session: RefCounted = _session()
		var game: Game = Game.new()
		var driver: Driver = Driver.new(session, game)
		if exhausted == "_current":
			session._current = 2147483647
		else:
			session._batch_id = 9223372036854775807
		var frame: int = session.status().current_frame
		var received: PackedInt64Array = session.received_frames()
		context.equal(driver.step(0, _samples(frame)).code, Types.Code.FRAME_EXHAUSTED, "terminal limit precedes input submission")
		context.equal(session.status().lifecycle, Types.Lifecycle.TERMINATED, "exhaustion cannot leave an input retry loop")
		context.equal(session.received_frames(), received, "exhausted step stages no new inputs")
		context.equal(game.trace.is_empty(), true, "exhausted step invokes no game callback")
		context.equal(driver.step(1, _samples(frame)).code, Types.Code.TERMINATED, "exhaustion remains terminal")


# Value: protects=a client that only holds the driver learns the session state and cause; fails_when=status, counters
# or the terminal reason stay hidden; why_new=other cases read the session directly; seam=none
func _client_status(context: RefCounted) -> void:
	var driver: RefCounted = Driver.new(_session(), Game.new())
	context.equal(driver.status().current_frame, 0, "fresh driver reports its boundary")
	context.equal(driver.statistics().advanced_frames, 0, "fresh driver has no counters")
	var result: RefCounted = driver.step(0, _samples(0))
	context.equal(result.code, Types.Code.OK, "first step advances")
	context.equal(driver.status().current_frame, 1, "driver reports the advanced boundary")
	context.equal(driver.statistics().advanced_frames, 1, "driver reports the advanced counter")
	context.equal(result.reason, Types.Code.OK, "a running session has no reason")
	context.equal(result.failure_frame, -1, "a running session has no failure frame")

	var game: Game = Game.new()
	game.fail_kind = Types.Kind.ADVANCE
	var failed_driver: RefCounted = Driver.new(_session(), game)
	var failed: RefCounted = failed_driver.step(0, _samples(0))
	context.equal(failed.code, Types.Code.CALLBACK_FAILED, "callback failure stops the step")
	context.equal(failed.reason, Types.Code.CALLBACK_FAILED, "the step keeps the exact cause")
	context.equal(failed.failure_frame, 0, "the step reports the failing frame")
	context.equal(failed_driver.status().reason, Types.Code.CALLBACK_FAILED, "the driver reports the exact cause")
	context.equal(failed_driver.status().lifecycle, Types.Lifecycle.TERMINATED, "the driver reports the stopped lifecycle")
	context.equal(failed_driver.status().failure_frame, 0, "the driver reports the failing frame")
