extends RefCounted

# Value: protects=driver-only retry and delay controls; fails_when=stalls hide owned samples or handlers change scheduling; why_new=expert tests bypass the driver; seam=none
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Fixture = preload("res://tests/unit/test_driver.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["stalled_retry", "delay_policy", "unconfigured", "rejected_input_time"])


func run_case(name: String, context: RefCounted) -> void:
	var driver: RefCounted = Driver.new()
	for method: String in ["scheduled_local_input", "input_delay", "set_input_delay"]:
		context.equal(driver.has_method(method), true, "driver exposes " + method)
		if not driver.has_method(method):
			context.finish()
			return
	call("_" + name, context)
	context.finish()


func _stalled_retry(context: RefCounted) -> void:
	var config: Config = Config.new()
	config.sync_test = false
	config.local_players = PackedInt32Array([0])
	config.check_distance = 0
	config.max_prediction_frames = 2
	config.history_slots = 3
	config.max_snapshot_bytes = 8
	config.storage_budget_bytes = 65536
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "remote-input session configured")
	var driver: RefCounted = Driver.new(session, Fixture.Game.new())
	for frame: int in 2:
		var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, frame, PackedByteArray([1]))]
		context.equal(driver.step(frame, samples).code, Types.Code.OK, "prediction advances")
	var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 2, PackedByteArray([9]))]
	context.equal(driver.step(2, samples).code, Types.Code.PREDICTION_STALL, "prediction boundary retains sample")
	var retained: Types.InputResult = driver.scheduled_local_input(0)
	context.equal(retained.code, Types.Code.OK, "driver reveals retained sample")
	context.equal(retained.frame, 2, "retained scheduled frame")
	context.bytes_equal(retained.bytes, PackedByteArray([9]), 2, "retained original input")
	retained.bytes[0] = 99
	context.bytes_equal(driver.scheduled_local_input(0).bytes, PackedByteArray([9]), 2, "returned bytes cannot change retry")
	context.equal(driver.scheduled_local_input(1).code, Types.Code.INVALID_PLAYER, "remote slot has no local sample")
	for frame: int in 2:
		context.equal(session.receive_input(1, frame, PackedByteArray([3])).code, Types.Code.OK, "transport supplies remote input")
	var empty: Array[Driver.LocalInput] = []
	context.equal(driver.step(3, empty).code, Types.Code.OK, "retry consumes retained sample without resampling")
	context.equal(driver.status().current_frame, 3, "retry advances exactly once")
	context.equal(driver.scheduled_local_input(0).code, Types.Code.MISSING_LOCAL_INPUT, "successful retry releases sample")
	context.bytes_equal(retained.bytes, PackedByteArray([99]), 2, "retained result survives later steps")


func _delay_policy(context: RefCounted) -> void:
	var session: Session = Fixture.new()._session()
	var driver: Driver = Driver.new(session, Fixture.Game.new())
	context.equal(driver.input_delay(0), 0, "initial local delay")
	context.equal(driver.input_delay(8), -1, "invalid slot sentinel")
	context.equal(driver.set_input_delay(0, 1).code, Types.Code.OK, "delay applies before first sample")
	context.equal(driver.input_delay(0), 1, "new delay visible")
	var handler_codes: PackedInt32Array = PackedInt32Array()
	var owner: WeakRef = weakref(driver)
	driver.step_completed.connect(
		func(_code: int, _before: int, _after: int) -> void:
			var target: RefCounted = owner.get_ref()
			handler_codes.append(target.set_input_delay(0, 2).code),
	)
	context.equal(driver.step(0, Fixture.new()._samples(0)).code, Types.Code.OK, "delayed driver step")
	context.equal(handler_codes, PackedInt32Array([Types.Code.BUSY]), "completion handler cannot change scheduling")
	context.equal(driver.input_delay(0), 1, "handler leaves delay unchanged")
	context.equal(driver.set_input_delay(0, 0).code, Types.Code.UNSUPPORTED, "decrease after submission refused")
	context.equal(driver.set_input_delay(0, 2).code, Types.Code.OK, "between-step increase accepted")
	context.equal(driver.input_delay(0), 2, "accepted increase observable")
	for delay: int in [-1, 125, 9223372036854775803, 9223372036854775807]:
		context.equal(session.set_input_delay(0, delay).code, Types.Code.INVALID_CONFIGURATION, "invalid expert delay %d" % delay)
		context.equal(driver.set_input_delay(0, delay).code, Types.Code.INVALID_CONFIGURATION, "invalid driver delay %d" % delay)
		context.equal(driver.input_delay(0), 2, "invalid update preserves delay")
		context.equal(session.received_frames()[0], 2, "invalid update preserves latest scheduled frame")
	context.equal(driver.step(1, Fixture.new()._samples(1)).code, Types.Code.OK, "next valid sample advances")
	context.equal(session.received_frames()[0], 3, "next input retains the accepted delay")


func _unconfigured(context: RefCounted) -> void:
	var driver: RefCounted = Driver.new()
	context.equal(driver.input_delay(0), -1, "unconfigured delay sentinel")
	context.equal(driver.set_input_delay(0, 1).code, Types.Code.NOT_CONFIGURED, "unconfigured setter is explicit")
	context.equal(driver.scheduled_local_input(0).code, Types.Code.NOT_CONFIGURED, "unconfigured sample read is explicit")


# Value: protects=rejected local lists preserve the last accepted clock; fails_when=poll commits before validation; why_new=input retry tests reuse one time; seam=none
func _rejected_input_time(context: RefCounted) -> void:
	for rejection: String in ["null", "player", "frame", "width", "duplicate", "incomplete", "retained", "recovery"]:
		var session: Session = Fixture.new()._session()
		var game: RefCounted = Fixture.Game.new()
		var driver: RefCounted = Driver.new(session, game)
		context.equal(driver.step(10, Fixture.new()._samples(0)).code, Types.Code.OK, "initial accepted time: " + rejection)
		var rejected: Array[Driver.LocalInput] = Fixture.new()._samples(1)
		var expected: int = Types.Code.INVALID_CONFIGURATION
		match rejection:
			"null":
				rejected.append(null)
			"player":
				rejected.append(Driver.LocalInput.new(-1, 1, PackedByteArray([1])))
				expected = Types.Code.INVALID_PLAYER
			"frame":
				rejected.append(Driver.LocalInput.new(0, 0, PackedByteArray([1])))
				expected = Types.Code.INVALID_FRAME
			"width":
				rejected.append(Driver.LocalInput.new(0, 1, PackedByteArray()))
				expected = Types.Code.INPUT_WIDTH
			"duplicate":
				rejected.append(Driver.LocalInput.new(0, 1, PackedByteArray([99])))
				expected = Types.Code.INPUT_ALREADY_SUBMITTED
			"incomplete":
				rejected.pop_back()
				expected = Types.Code.MISSING_LOCAL_INPUT
			"retained":
				context.equal(session.submit_local_input(0, 1, PackedByteArray([99])).code, Types.Code.OK, "expert stages a current sample")
				expected = Types.Code.INPUT_ALREADY_SUBMITTED
		var before: PackedStringArray = game.trace.duplicate()
		if rejection == "recovery":
			context.equal(driver.recover(9).code, Types.Code.INVALID_TIME, "unsupported recovery still validates time first")
			context.equal(driver.recover(100).code, Types.Code.UNSUPPORTED, "sync-test does not accept recovery")
		else:
			context.equal(driver.step(9, rejected).code, Types.Code.INVALID_TIME, "time rejection retains priority: " + rejection)
			context.equal(driver.step(100, rejected).code, expected, "reject invalid list: " + rejection)
		context.equal(driver.status().current_frame, 1, "rejected list does not advance: " + rejection)
		context.equal(game.trace, before, "rejected list invokes no callbacks: " + rejection)
		var prefix_slot: int = 0 if rejection == "incomplete" else 1
		context.equal(driver.scheduled_local_input(prefix_slot).code, Types.Code.MISSING_LOCAL_INPUT, "rejected prefix remains unstaged: " + rejection)
		var corrected: Array[Driver.LocalInput] = Fixture.new()._samples(1)
		if rejection == "retained":
			corrected[0] = Driver.LocalInput.new(0, 1, PackedByteArray([99]))
		context.equal(driver.step(10, corrected).code, Types.Code.OK, "corrected retry retains accepted time: " + rejection)
		context.equal(driver.step(20, Fixture.new()._samples(2)).code, Types.Code.OK, "valid input commits newer clock: " + rejection)
		context.equal(driver.step(19, Fixture.new()._samples(3)).code, Types.Code.INVALID_TIME, "accepted clock stays monotonic: " + rejection)
