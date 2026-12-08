extends RefCounted

# Value: protects=owned bounded divergence evidence; fails_when=trace changes simulation or exports identities;
# why_new=counter diagnostics omit canonical payloads; seam=none
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Reader = preload("res://addons/fortress_rollback/core/diagnostic_trace_reader.gd")
const Fixture = preload("res://tests/unit/test_driver.gd")


class SyncRestoreGame:
	extends Fixture.Game

	var restore_delta: int = 0


	func save_state(frame: int, writer: RefCounted) -> Driver.SaveResult:
		var saved: Driver.SaveResult = super.save_state(frame, writer)
		saved.checksum = _checksum_bytes()
		return saved


	func load_state(frame: int, reader: RefCounted) -> bool:
		if not super.load_state(frame, reader):
			return false
		value += restore_delta
		return true


class EmptySnapshotGame:
	extends RefCounted

	var driver: WeakRef
	var restored_rows: Array[Dictionary] = []


	func save_state(_frame: int, _writer: RefCounted) -> Driver.SaveResult:
		var checksum: PackedByteArray = PackedByteArray()
		checksum.resize(16)
		return Driver.SaveResult.new(true, checksum)


	func load_state(_frame: int, reader: RefCounted) -> bool:
		return reader.is_complete()


	func simulate_frame(frame: int, _inputs: Types.FrameInputs) -> bool:
		if frame == 1:
			var report: Dictionary = driver.get_ref().diagnostic_trace()
			restored_rows.append(report.frames[0])
		return true


func cases() -> PackedStringArray:
	return PackedStringArray(["owned_window", "disabled_equality", "bounds", "failed_callback", "local_divergence", "distance_one", "rollback_window", "driver_export"])


func run_case(name: String, context: RefCounted) -> void:
	var session: Session = Session.new()
	context.equal(session.has_method("diagnostic_trace"), true, "canonical diagnostic trace API exists")
	if not session.has_method("diagnostic_trace"):
		context.finish()
		return
	if name == "driver_export":
		_driver_export(context)
	elif name == "bounds":
		_bounds(context)
	elif name == "local_divergence":
		_local_divergence(context)
	elif name == "distance_one":
		_distance_one(context)
	elif name == "rollback_window":
		_rollback_window(context)
		_empty_rollback_window(context)
	else:
		_run(context, name)
	context.finish()


func _config(enabled: bool) -> Config:
	var config: Config = Config.new()
	config.max_snapshot_bytes = 8
	config.max_prediction_frames = 2
	config.check_distance = 2
	config.history_slots = 3
	config.storage_budget_bytes = 65536
	config.set("diagnostic_trace_frames", 3 if enabled else 0)
	config.set("diagnostic_seed", "1701")
	config.set("diagnostic_version", "fixture-v1")
	config.set("diagnostic_replay_command", "fixture --seed 1701")
	return config


func _run(context: RefCounted, name: String) -> void:
	var config: Config = _config(name != "disabled_equality")
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure trace")
	var game: RefCounted = Fixture.Game.new()
	var driver: Driver = Driver.new(session, game)
	var other: Session = Session.new()
	context.equal(other.configure(_config(false)), Types.Code.OK, "configure disabled reference")
	var reference: RefCounted = Fixture.Game.new()
	var other_driver: Driver = Driver.new(other, reference)
	var fixture: RefCounted = Fixture.new()
	for frame: int in range(9):
		var expected_code: int = other_driver.step(frame, fixture._samples(frame)).code
		context.equal(driver.step(frame, fixture._samples(frame)).code, expected_code, "trace preserves callback outcome")
		context.equal(game.value, reference.value, "trace preserves canonical simulation")
		context.equal(game.trace, reference.trace, "trace never adds game callbacks")
	var report: Dictionary = session.call("diagnostic_trace")
	if name == "disabled_equality":
		context.equal(report, { }, "disabled captures no evidence")
		return
	context.equal(report.schema, "fortress-canonical-trace-v1", "versioned canonical trace")
	context.equal(report.seed, "1701", "explicit application seed")
	context.equal(report.application_version, "fixture-v1", "explicit application version")
	context.equal(report.replay_command, "fixture --seed 1701", "application replay command")
	context.equal(report.frames.size(), 3, "strict retained frame bound after rolling and resimulation")
	context.equal(report.frames[0].frame, 6, "window starts at retained boundary")
	context.equal(report.frames[2].frame, 8, "window ends at last completed simulated input")
	for row: Dictionary in report.frames:
		context.equal(row.state.hex_decode().size(), 8, "complete canonical SAVE bytes")
		context.equal(row.inputs.size(), 2, "complete per-player applied input")
		context.equal(row.inputs[0].bytes.hex_decode(), fixture._samples(row.frame)[0].bytes, "original applied input bytes")
	for offset: int in range(report.frames.size() - 1):
		var row: Dictionary = report.frames[offset]
		var replayed: int = row.state.hex_decode().decode_s64(0)
		for input: Dictionary in row.inputs:
			replayed = replayed * 3 + input.bytes.hex_decode()[0] + row.frame
		context.equal(replayed, report.frames[offset + 1].state.hex_decode().decode_s64(0), "independent replay reproduces next canonical saved boundary")
	context.equal(report.retained_payload_bytes <= report.max_payload_bytes, true, "retained payload obeys exact bound")
	context.equal(JSON.stringify(report).to_utf8_buffer().size() <= report.max_export_bytes, true, "compact JSON obeys declared export bound")
	report.frames[0].inputs[0].bytes = "mutated"
	report.frames[0].state = "mutated"
	var fresh: Dictionary = session.call("diagnostic_trace")
	context.equal(fresh.frames[0].state != "mutated" and fresh.frames[0].inputs[0].bytes != "mutated", true, "deep caller ownership")
	if name == "failed_callback":
		game.fail_kind = Types.Kind.ADVANCE
		context.equal(driver.step(9, fixture._samples(9)).code, Types.Code.CALLBACK_FAILED, "failed callback terminates")
		var failed: Dictionary = session.call("diagnostic_trace")
		context.equal(failed.frames[-1].inputs.is_empty(), true, "failed ADVANCE never claims applied input")


# Value: protects=canonical comparison evidence under a checksum collision; fails_when=only the checksum or retained row is captured;
# why_new=the normal diagnostic window stores only the latest state; seam=none
func _local_divergence(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	for limit: int in [1, 4]:
		var config: Config = _config(true)
		config.diagnostic_trace_frames = limit
		for omit: bool in [false, true]:
			var session: Session = Session.new()
			context.equal(session.configure(config), Types.Code.OK, "configure sync test with bounded diagnostics")
			var game: SyncRestoreGame = SyncRestoreGame.new()
			var driver: Driver = Driver.new(session, game)
			for frame: int in range(3):
				context.equal(driver.step(frame, fixture._samples(frame)).code, Types.Code.OK, "save original states before the first rewind")
			game.restore_delta = 1 if omit else 0
			context.equal(driver.step(3, fixture._samples(3)).code, Types.Code.OK, "resimulate an original input prefix")
			var previous_trace: PackedStringArray = game.trace.duplicate()
			var result: Driver.StepResult = driver.step(4, fixture._samples(4))
			var report: Dictionary = driver.diagnostic_trace()
			var divergence: Dictionary = report.first_divergence
			if not omit:
				context.equal(result.code, Types.Code.OK, "a complete restore passes the same canonical checks")
				context.equal(divergence, { }, "healthy control has no divergence evidence")
				continue

			context.equal(result.code, Types.Code.DESYNC, "the wrong restore value causes a real sync-test failure")
			context.equal(result.failure_frame, 2, "the earliest resaved boundary fails")
			context.equal(result.failure_kind, -1, "preflight detection has no active request")
			context.equal(game.trace, previous_trace, "detection executes no extra callbacks")
			context.equal(divergence.frame, 2, "the first comparison boundary is frozen")
			context.equal(divergence.source, "sync_test_snapshot", "local comparison has its own source")
			context.equal(divergence.local_checksum, divergence.remote_checksum, "constant checksum collides")
			var original: PackedByteArray = game.snapshots[2]
			var changed: PackedByteArray = original.duplicate()
			changed.encode_s64(0, original.decode_s64(0) + 9)
			context.equal(game.snapshots[3], changed, "one altered LOAD changes the next saved canonical state")
			context.equal(divergence.get("original_state"), original.hex_encode(), "first-save bytes survive the rewritten history")
			context.equal(divergence.get("resimulated_state"), changed.hex_encode(), "resimulated bytes survive the trace window")
			context.equal(divergence.snapshot_available, limit == 4, "rolling-row availability is independent of the comparison")
			context.equal(report.max_payload_bytes, limit * (8 + 16 + 2) + 16, "budget reserves both maximum-sized snapshots")
			context.equal(report.retained_payload_bytes, report.max_payload_bytes, "full rolling window and exact snapshot pair consume the payload budget")
			context.equal(JSON.stringify(report).to_utf8_buffer().size() <= report.max_export_bytes, true, "comparison export stays in budget")
			if limit == 4:
				var prefix: Dictionary = report.frames[1]
				context.equal(prefix.frame, 1, "prefix starts at the loaded boundary")
				context.equal(prefix.inputs[1].bytes.hex_decode(), fixture._samples(1)[1].bytes, "original input to the differing save is retained")
			divergence.original_state = "edited"
			context.equal(driver.diagnostic_trace().first_divergence.get("original_state"), original.hex_encode(), "caller cannot mutate the pair")


# Value: protects=one-frame comparison before forward simulation; fails_when=both saves occur after rewind;
# why_new=distance two has an interior resave; seam=none
func _distance_one(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	var config: Config = _config(true)
	config.check_distance = 1
	config.max_prediction_frames = 1
	config.history_slots = 2
	config.diagnostic_trace_frames = 2
	var reference_config: Config = _config(false)
	reference_config.check_distance = 0
	var reference: Fixture.Game = Fixture.Game.new()
	var reference_session: Session = Session.new()
	context.equal(reference_session.configure(reference_config), Types.Code.OK, "configure uninterrupted reference")
	var reference_driver: Driver = Driver.new(reference_session, reference)
	var canonical: Array[int] = [reference.value]
	for frame: int in range(9):
		context.equal(reference_driver.step(frame, fixture._samples(frame)).code, Types.Code.OK, "uninterrupted advance")
		canonical.append(reference.value)
	for corrupt_frame: int in [-1, 2, 8]:
		var session: Session = Session.new()
		context.equal(session.configure(config), Types.Code.OK, "configure one-frame comparison with two snapshot slots")
		var game: SyncRestoreGame = SyncRestoreGame.new()
		var driver: Driver = Driver.new(session, game)
		var expert_session: Session = Session.new()
		context.equal(expert_session.configure(config), Types.Code.OK, "configure the expert comparison")
		var expert_game: SyncRestoreGame = SyncRestoreGame.new()
		for frame: int in range(9):
			var prior_callbacks: int = game.trace.size()
			game.restore_delta = int(frame == corrupt_frame)
			expert_game.restore_delta = game.restore_delta
			var result: Driver.StepResult = driver.step(frame, fixture._samples(frame))
			var expert_code: int = fixture._expert_step(expert_session, expert_game, frame)
			context.equal(expert_code, result.code, "expert acknowledgement matches the driver outcome")
			context.equal(expert_game.trace, game.trace, "expert and driver execute the same callbacks")
			if frame == corrupt_frame:
				context.equal(result.code, Types.Code.DESYNC, "distance one detects the mismatching restore in the same step")
				context.equal(result.failure_frame, frame, "failure names the compared boundary")
				context.equal(result.failure_kind, Types.Kind.SAVE, "driver names the second SAVE that detected the mismatch")
				var expert_status: Types.Status = expert_session.status()
				context.equal(expert_status.failure_frame, frame, "expert failure names the compared boundary")
				context.equal(expert_status.failure_kind, Types.Kind.SAVE, "expert status names the second SAVE that detected the mismatch")
				context.equal(expert_status.current_frame, frame, "expert failure publishes no forward frame")
				context.equal(session.status().current_frame, frame, "the failed batch publishes no forward frame")
				context.equal(
					game.trace.slice(prior_callbacks),
					PackedStringArray(["save:%d" % frame, "load:%d" % (frame - 1), "advance:%d" % (frame - 1), "save:%d" % frame]),
					"compare before applying the new input",
				)
				var report: Dictionary = driver.diagnostic_trace()
				var divergence: Dictionary = report.first_divergence
				context.equal(divergence.get("local_checksum"), "00".repeat(16), "replayed checksum is constant")
				context.equal(divergence.get("remote_checksum"), "00".repeat(16), "original checksum collides")
				context.equal(divergence.get("original_state"), game.snapshots[-2].hex_encode() if game.snapshots.size() >= 2 else "", "first SAVE is preserved")
				context.equal(divergence.get("resimulated_state"), game.snapshots[-1].hex_encode(), "second SAVE is preserved")
				context.equal(game.value, canonical[frame] + 9, "exact canonical difference from the LOAD")
				context.equal(report.retained_payload_bytes <= report.max_payload_bytes, true, "comparison reuses the existing storage bound")
				break
			context.equal(result.code, Types.Code.OK, "complete restore passes one-frame comparison")
			context.equal(game.value, canonical[frame + 1], "canonical state matches the uninterrupted run after every step")


## A rollback that rewinds past the trace window must not blind the trace. The window follows the
## simulation back, so the frames that follow the rollback are recorded again.
func _rollback_window(context: RefCounted) -> void:
	var config: Config = _config(true)
	config.max_prediction_frames = 3
	config.check_distance = 3
	config.history_slots = 4
	config.set("diagnostic_trace_frames", 2)
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure trace")
	var game: RefCounted = Fixture.Game.new()
	game.trace_session = session
	var driver: Driver = Driver.new(session, game)
	var fixture: RefCounted = Fixture.new()
	for frame: int in range(9):
		context.equal(driver.step(frame, fixture._samples(frame)).code, Types.Code.OK, "rollback step keeps the session healthy")
	var captures: int = 0
	var after_rollback: bool = false
	for entry: String in game.trace:
		if entry.begins_with("load:"):
			after_rollback = true
		elif entry.begins_with("save:"):
			var captured: Dictionary = game.trace_reports[captures]
			captures += 1
			if after_rollback:
				after_rollback = false
				context.equal(captured.frames.size() > 0, true, "trace records the frames that follow a rollback")
				context.equal(captured.frames[0].state_available, true, "the restored boundary keeps its canonical state")
	context.equal(captures, game.trace_reports.size(), "every save captured the trace")
	var report: Dictionary = session.call("diagnostic_trace")
	context.equal(report.frames.size() <= 2, true, "trace keeps the retained frame bound")
	for offset: int in range(report.frames.size() - 1):
		context.equal(report.frames[offset + 1].frame, report.frames[offset].frame + 1, "retained frames stay contiguous")
	context.equal(report.frames[-1].frame, 8, "window ends at the last simulated frame")
	context.equal(report.frames[0].state_available, true, "the re-opened window keeps a restorable boundary")
	context.equal(Reader.decode(report, 2, 1, 8).size() > 0, true, "the re-opened window is consumable")
	session._originals[7].bytes[0] ^= 1
	context.equal(driver.step(9, fixture._samples(9)).code, Types.Code.DESYNC, "canonical mismatch detected after the rollbacks")
	var divergence: Dictionary = session.call("diagnostic_trace").first_divergence
	context.equal(divergence.frame, 7, "divergence frame frozen after a rollback")
	context.equal(divergence.source, "sync_test_snapshot", "canonical mismatch source")
	context.equal(divergence.snapshot_available, true, "divergence boundary kept its canonical state")
	context.equal(divergence, _divergence_evidence(_config(true)), "divergence evidence matches a session whose window covers the rollback")


# Value: protects=empty canonical LOAD beyond trace window; fails_when=empty is treated as missing;
# why_new=populated snapshot fixtures cannot distinguish those states; seam=none
func _empty_rollback_window(context: RefCounted) -> void:
	var config: Config = _config(true)
	config.max_prediction_frames = 3
	config.check_distance = 3
	config.history_slots = 4
	config.diagnostic_trace_frames = 2
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure short trace with a longer rewind")
	var game: EmptySnapshotGame = EmptySnapshotGame.new()
	var driver: Driver = Driver.new(session, game)
	game.driver = weakref(driver)
	var fixture: RefCounted = Fixture.new()
	for frame: int in range(5):
		context.equal(driver.step(frame, fixture._samples(frame)).code, Types.Code.OK, "empty snapshots save and load")
	context.equal(game.restored_rows.size(), 2, "frame one runs before and after rewind")
	var row: Dictionary = game.restored_rows[-1]
	context.equal(row.frame, 1, "rewind records the returned boundary")
	context.equal(row.state, "", "state payload is empty")
	context.equal(row.state_available, true, "a completed empty LOAD has a snapshot")
	context.equal(row.checksum, "00".repeat(16), "restored checksum survives the rewind")


## The frozen divergence of a session that diverges after the same frames.
func _divergence_evidence(config: Config) -> Dictionary:
	var session: Session = Session.new()
	session.configure(config)
	var game: RefCounted = Fixture.Game.new()
	var driver: Driver = Driver.new(session, game)
	var fixture: RefCounted = Fixture.new()
	for frame: int in range(9):
		driver.step(frame, fixture._samples(frame))
	session._originals[7].bytes[0] ^= 1
	driver.step(9, fixture._samples(9))
	return session.call("diagnostic_trace").first_divergence


func _bounds(context: RefCounted) -> void:
	var config: Config = _config(true)
	config.set("diagnostic_trace_frames", 129)
	context.equal(config.validate(), Types.Code.INVALID_CONFIGURATION, "hard history limit")
	config = _config(true)
	var required: int = config.required_storage_bytes()
	config.storage_budget_bytes = required - 1
	context.equal(config.validate(), Types.Code.INVALID_CONFIGURATION, "trace reservation included in explicit storage budget")
	config.storage_budget_bytes = required
	context.equal(config.validate(), Types.Code.OK, "exact budget accepted")
	config.set("diagnostic_replay_command", "x".repeat(513))
	context.equal(config.validate(), Types.Code.INVALID_CONFIGURATION, "metadata bounded before capture")


# Value: protects=driver-only owned failure evidence; fails_when=export needs expert ownership; why_new=trace tests retain sessions; seam=none
func _driver_export(context: RefCounted) -> void:
	var empty: RefCounted = Driver.new()
	context.equal(empty.has_method("diagnostic_trace"), true, "driver exposes canonical failure evidence")
	if not empty.has_method("diagnostic_trace"):
		return
	context.equal(empty.call("diagnostic_trace"), { }, "unconfigured driver has no canonical evidence")
	var fixture: RefCounted = Fixture.new()
	for enabled: bool in [false, true]:
		var session: Session = Session.new()
		context.equal(session.configure(_config(enabled)), Types.Code.OK, "configure diagnostic policy")
		var game: RefCounted = Fixture.Game.new()
		var driver: RefCounted = Driver.new(session, game)
		var notices: Array[Dictionary] = []
		var owner: WeakRef = weakref(driver)
		driver.step_completed.connect(
			func(_code: int, _before: int, _after: int) -> void:
				notices.append(owner.get_ref().diagnostic_trace()),
		)
		for frame: int in range(4):
			context.equal(driver.step(frame, fixture._samples(frame)).code, Types.Code.OK, "complete steps before failure")
		var retained: Dictionary = driver.call("diagnostic_trace")
		context.equal(retained, session.diagnostic_trace(), "facade matches expert evidence")
		if enabled:
			context.equal(retained.frames.size(), 3, "driver preserves bounded window")
			context.equal(retained.frames[-1].frame, 3, "driver records completed inputs")
			context.equal(retained.frames[-1].inputs.size(), 2, "evidence includes canonical per-player inputs")
			var edited: Dictionary = driver.call("diagnostic_trace")
			edited.frames[0].state = "mutated"
			edited.frames[0].inputs[0].bytes = "mutated"
			edited.first_divergence.source = "mutated"
			context.equal(driver.call("diagnostic_trace"), retained, "nested export mutation cannot change retained evidence")
		else:
			context.equal(retained, { }, "disabled capture exports no payloads")
		game.fail_kind = Types.Kind.ADVANCE
		context.equal(driver.step(4, fixture._samples(4)).code, Types.Code.CALLBACK_FAILED, "actual callback failure stops driver")
		var failed: Dictionary = driver.call("diagnostic_trace")
		context.equal(failed, session.diagnostic_trace(), "terminal evidence matches expert export")
		context.equal(notices[-1], failed, "completion handler sees final failure evidence")
		context.equal(notices[3], retained, "earlier owned evidence survives rollback and failure")
		if enabled:
			context.equal(failed.frames[-1].frame, 2, "failed rollback stops at its actual boundary")
			context.equal(failed.frames[-1].inputs.is_empty(), true, "failed callback never claims applied inputs")
		context.equal(driver.configure(fixture._session(), Fixture.Game.new()), Types.Code.OK, "replace stopped session")
		context.equal(driver.call("diagnostic_trace"), { }, "replacement clears the previous session evidence")
		context.equal(notices[-1], failed, "retained failure evidence survives replacement")
