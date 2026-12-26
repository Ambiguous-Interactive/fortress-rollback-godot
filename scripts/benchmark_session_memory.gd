extends "res://scripts/benchmark_session_hot_path.gd"

const MEMORY_SAMPLES: int = 3
const MEMORY_CONTROL_BYTES: int = 1024 * 1024
const ALLOCATION_CONTROL_OBJECTS: int = 256
const ALLOCATION_CONTROL_CLIENT_OBJECTS: int = 8
const LONG_RUN_FRAMES: int = 8192
const LONG_RUN_REPEATS: int = 2
const LONG_RUN_HOLD_EVERY: int = 256
const LONG_RUN_HOLD_ATTEMPTS: int = 12
const LONG_RUN_CHECKSUMS: Dictionary = { 2: 7234891169802284745, 4: 7108489827279775362, 8: 7812114716214249382 }
const LONG_RUN_STALLS: int = 155
const LONG_RUN_ROLLBACKS: int = 1024
const LONG_RUN_STEPS: int = 8347

var _live: LiveMemory
var _peak_plan_requests: int


class LiveMemory:
	extends RefCounted

	var contiguous: bool = true
	var count: int = 0
	var first_bytes: int = 0
	var last_bytes: int = 0
	var minimum_bytes: int = 0
	var maximum_bytes: int = 0
	var first_objects: int = 0
	var last_objects: int = 0
	var minimum_objects: int = 0
	var maximum_objects: int = 0
	var first_frame: int


	func _init(start: int) -> void:
		first_frame = start


	func sample(frame: int) -> void:
		if frame < first_frame and count == 0:
			return
		if frame != first_frame + count:
			contiguous = false
			return
		last_bytes = OS.get_static_memory_usage()
		last_objects = int(Performance.get_monitor(Performance.OBJECT_COUNT))
		if count == 0:
			first_bytes = last_bytes
			minimum_bytes = last_bytes
			first_objects = last_objects
			minimum_objects = last_objects
		count += 1
		minimum_bytes = mini(minimum_bytes, last_bytes)
		maximum_bytes = maxi(maximum_bytes, last_bytes)
		minimum_objects = mini(minimum_objects, last_objects)
		maximum_objects = maxi(maximum_objects, last_objects)


	func report() -> Dictionary:
		return {
			"samples": count,
			"first_frame": first_frame,
			"first_bytes": first_bytes,
			"last_bytes": last_bytes,
			"min_bytes": minimum_bytes,
			"max_bytes": maximum_bytes,
			"first_objects": first_objects,
			"last_objects": last_objects,
			"min_objects": minimum_objects,
			"max_objects": maximum_objects,
		}


class AllocationMeter:
	extends RefCounted

	var frame_objects: int = 0
	var frame_bytes: int = 0
	var entry_objects: int = 0
	var entry_bytes: int = 0
	var library_objects: int = 0
	var library_bytes: int = 0
	var client_objects: int = 0
	var client_bytes: int = 0
	var _library_entry_objects: int = 0
	var _library_entry_bytes: int = 0


	func begin_frame() -> void:
		frame_objects = int(Performance.get_monitor(Performance.OBJECT_COUNT))
		frame_bytes = OS.get_static_memory_usage()


	func callback_begin() -> void:
		entry_objects = int(Performance.get_monitor(Performance.OBJECT_COUNT))
		entry_bytes = OS.get_static_memory_usage()
		observe_library()


	func library_begin() -> void:
		_library_entry_objects = int(Performance.get_monitor(Performance.OBJECT_COUNT))
		_library_entry_bytes = OS.get_static_memory_usage()


	func library_end() -> void:
		var now_objects: int = int(Performance.get_monitor(Performance.OBJECT_COUNT))
		var now_bytes: int = OS.get_static_memory_usage()
		library_objects = maxi(library_objects, now_objects - frame_objects)
		library_bytes = maxi(library_bytes, now_bytes - frame_bytes)
		entry_objects += now_objects - _library_entry_objects
		entry_bytes += now_bytes - _library_entry_bytes


	func observe_library() -> void:
		library_objects = maxi(library_objects, int(Performance.get_monitor(Performance.OBJECT_COUNT)) - frame_objects)
		library_bytes = maxi(library_bytes, OS.get_static_memory_usage() - frame_bytes)


	func callback_end() -> void:
		client_objects = maxi(client_objects, int(Performance.get_monitor(Performance.OBJECT_COUNT)) - entry_objects)
		client_bytes = maxi(client_bytes, OS.get_static_memory_usage() - entry_bytes)


	func report() -> Dictionary:
		return { "library_objects": library_objects, "library_bytes": library_bytes, "client_objects": client_objects, "client_bytes": client_bytes }


# Allocation-free callback game: reuses scratch buffers and one SaveResult, or keeps owned read results for the callback.
class MeterGame:
	extends RefCounted

	var state: PackedByteArray = PackedByteArray()
	var checksum_bytes: PackedByteArray = PackedByteArray()
	var checksum: int = HASH_OFFSET
	var scratch: PackedByteArray = PackedByteArray()
	var saved: Driver.SaveResult
	var meter: AllocationMeter
	var owned_read: bool = false
	var reads: Array[Types.InputResult] = []


	func _init(players: int = 2, use_owned_read: bool = false) -> void:
		state.resize(STATE_BYTES)
		state.fill(1)
		checksum_bytes.resize(16)
		checksum_bytes[15] = 255
		scratch.resize(1)
		saved = Driver.SaveResult.new(true, checksum_bytes)
		owned_read = use_owned_read
		if owned_read:
			reads.resize(players)


	func save_state(_frame: int, writer: RefCounted) -> Driver.SaveResult:
		if meter != null:
			meter.callback_begin()
			meter.library_begin()
		writer.write_bytes(state)
		if meter != null:
			meter.library_end()
			meter.callback_end()
		return saved


	func load_state(_frame: int, reader: RefCounted) -> bool:
		if meter != null:
			meter.callback_begin()
			meter.library_begin()
		var ok: bool = reader.read_into(state) == Status.Code.OK and reader.is_complete()
		if meter != null:
			meter.library_end()
			meter.callback_end()
		return ok


	func simulate_frame(_frame: int, inputs: Types.FrameInputs) -> bool:
		if meter != null:
			meter.callback_begin()
		for player: int in range(inputs.player_count()):
			if owned_read:
				var sample: Types.InputResult = inputs.read(player)
				reads[player] = sample
				checksum = _hash(sample.bytes, sample.status)
			else:
				if inputs.read_into(player, scratch) != Types.Code.OK:
					return false
				checksum = _hash(scratch, inputs.input_status(player))
		if meter != null:
			meter.callback_end()
		if owned_read:
			for index: int in range(reads.size()):
				reads[index] = null
		return true


	func _hash(bytes: PackedByteArray, status: int) -> int:
		var value: int = checksum
		for byte: int in bytes:
			value = ((value ^ byte) * HASH_PRIME) & HASH_MASK
		return ((value ^ status) * HASH_PRIME) & HASH_MASK


func _initialize() -> void:
	quit(0 if _report_memory() else 1)


func _advance(session: RefCounted, state: PackedByteArray, checksum: int) -> int:
	var updated_checksum: int = super._advance(session, state, checksum)
	var completed_frame: int = session.status().current_frame
	# The finished plan remains owned by the session until the next batch opens.
	_peak_plan_requests = maxi(_peak_plan_requests, session._plan.size())
	_live.sample(completed_frame)
	return updated_checksum


func _report_memory() -> bool:
	var rows: Array[Dictionary] = []
	var allocation_paths: Array[Dictionary] = []
	var long_runs: Array[Dictionary] = []
	var peak_before: int = OS.get_static_memory_peak_usage()
	var baseline_bytes: int = OS.get_static_memory_usage()
	var process_objects: int = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var profiles: Dictionary = SESSION_PROFILES if "--all-profiles" in OS.get_cmdline_user_args() else { "standard": SESSION_PROFILES["standard"] }
	for profile: String in profiles:
		if not _append_profile(profile, rows):
			return false
	_select_profile("standard")
	if not _append_allocation_paths(allocation_paths):
		return false
	if not _append_long_runs(long_runs):
		return false
	var peak_after: int = OS.get_static_memory_peak_usage()
	var memory_control: Dictionary = _memory_control()
	if memory_control.is_empty():
		return false
	var allocation_control: Dictionary = _allocation_control()
	if allocation_control.is_empty():
		return false
	var report: Dictionary = {
		"engine": Engine.get_version_info().string,
		"os": OS.get_name(),
		"os_version": OS.get_version(),
		"logical_cpus": OS.get_processor_count(),
		"frames": FRAMES,
		"profiles": profiles,
		"storage_budget_bytes": STORAGE_BUDGET_BYTES,
		"process_baseline": { "live_bytes": baseline_bytes, "objects": process_objects },
		"process_peak_before_bytes": peak_before,
		"process_peak_after_bytes": peak_after,
		"memory_control": memory_control,
		"allocation_control": allocation_control,
		"reports": rows,
		"allocation_paths": allocation_paths,
		"long_run": { "frames": LONG_RUN_FRAMES, "repeats": LONG_RUN_REPEATS, "reports": long_runs },
	}
	print(JSON.stringify(report))
	return true


func _memory_control() -> Dictionary:
	var control: PackedByteArray = PackedByteArray()
	var before: int = OS.get_static_memory_usage()
	if control.resize(MEMORY_CONTROL_BYTES) != OK:
		push_error("failed to allocate the memory control")
		return { }
	control.fill(255)
	var held: int = OS.get_static_memory_usage()
	control.clear()
	var released: int = OS.get_static_memory_usage()
	if held - before < MEMORY_CONTROL_BYTES or held - released < MEMORY_CONTROL_BYTES:
		push_error("Godot static memory counter missed the retained buffer: before=%d held=%d released=%d" % [before, held, released])
		return { }
	return { "buffer_bytes": MEMORY_CONTROL_BYTES, "growth_bytes": held - before, "release_bytes": held - released }


func _allocation_control() -> Dictionary:
	var before: int = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var keep: Array[RefCounted] = []
	for _index: int in range(ALLOCATION_CONTROL_OBJECTS):
		keep.append(RefCounted.new())
	var held: int = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	keep.clear()
	var released: int = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	if held - before != ALLOCATION_CONTROL_OBJECTS or held - released != ALLOCATION_CONTROL_OBJECTS:
		push_error("Godot object counter missed the retained objects: before=%d held=%d released=%d" % [before, held, released])
		return { }
	var meter: AllocationMeter = AllocationMeter.new()
	meter.begin_frame()
	var library_keep: Array[RefCounted] = []
	for _index: int in range(ALLOCATION_CONTROL_OBJECTS):
		library_keep.append(RefCounted.new())
	meter.callback_begin()
	var client_keep: Array[RefCounted] = []
	for _index: int in range(ALLOCATION_CONTROL_OBJECTS):
		client_keep.append(RefCounted.new())
	meter.callback_end()
	var measured: Dictionary = meter.report()
	library_keep.clear()
	client_keep.clear()
	if measured.library_objects != ALLOCATION_CONTROL_OBJECTS or measured.client_objects != ALLOCATION_CONTROL_OBJECTS or measured.client_bytes <= 0:
		push_error("AllocationMeter missed retained allocations: %s" % [str(measured)])
		return { }
	var nested: AllocationMeter = AllocationMeter.new()
	nested.begin_frame()
	nested.callback_begin()
	nested.library_begin()
	var nested_library: Array[RefCounted] = []
	for _index: int in range(ALLOCATION_CONTROL_OBJECTS):
		nested_library.append(RefCounted.new())
	nested.library_end()
	var nested_client: Array[RefCounted] = []
	for _index: int in range(ALLOCATION_CONTROL_CLIENT_OBJECTS):
		nested_client.append(RefCounted.new())
	nested.callback_end()
	var nested_report: Dictionary = nested.report()
	nested_library.clear()
	nested_client.clear()
	if (
		nested_report.library_objects != ALLOCATION_CONTROL_OBJECTS \
				or nested_report.library_bytes <= 0 \
				or nested_report.client_objects != ALLOCATION_CONTROL_CLIENT_OBJECTS \
				or nested_report.client_bytes <= 0
	):
		push_error("AllocationMeter misclassified nested library work: %s" % [str(nested_report)])
		return { }
	return { "objects": ALLOCATION_CONTROL_OBJECTS, "growth": held - before, "release": held - released, "meter": measured, "nested": nested_report }


func _append_profile(profile: String, rows: Array[Dictionary]) -> bool:
	var checksums: Dictionary = _select_profile(profile)
	var first_frame: int = maxi(QUEUE_CAPACITY, _prediction_window + 2)
	var workloads: Array[String] = ["steady"]
	if _prediction_window > 0:
		workloads.append("rollback")
	for players: int in PLAYER_COUNTS:
		for workload: String in workloads:
			var expected_requests: int = 2 * _prediction_window if workload == "rollback" else (2 if _prediction_window > 0 else 1)
			for repetition: int in range(MEMORY_SAMPLES):
				_live = LiveMemory.new(first_frame)
				_peak_plan_requests = 0
				var run: Dictionary = _steady_run(players) if workload == "steady" else _rollback_run(players)
				if run.get("checksum", -1) != checksums[workload][players] or not _live.contiguous or _live.count != FRAMES - first_frame + 1:
					push_error("memory workload %s/%d/%d did not reach its expected checksum and sample count [%s]" % [workload, players, repetition + 1, profile])
					return false
				if _peak_plan_requests != expected_requests:
					push_error("memory workload %s/%d/%d plan high-water was %d, expected %d" % [workload, players, repetition + 1, _peak_plan_requests, expected_requests])
					return false
				rows.append(
					{
						"profile": profile,
						"players": players,
						"workload": workload,
						"run": repetition + 1,
						"live": _live.report(),
						"checksum": str(run.checksum),
						"peak_plan_requests": _peak_plan_requests,
					}
				)
	return true


func _append_allocation_paths(rows: Array[Dictionary]) -> bool:
	for workload: String in ["steady", "rollback"]:
		for players: int in PLAYER_COUNTS:
			for owned: bool in [false, true]:
				var row: Dictionary = _measure_driver_path(players, workload, false, owned)
				if row.is_empty():
					return false
				rows.append(row)
			var local_row: Dictionary = _measure_driver_path(players, workload, true, false)
			if local_row.is_empty():
				return false
			rows.append(local_row)
	return true


func _measure_driver_path(players: int, workload: String, byte_only: bool, owned_read: bool) -> Dictionary:
	var game: MeterGame = MeterGame.new(players, owned_read)
	var meter: AllocationMeter = AllocationMeter.new()
	game.meter = meter
	var base_objects: int = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var base_bytes: int = OS.get_static_memory_usage()
	var session: RefCounted = _session(players)
	var driver: RefCounted = Driver.new(session, game)
	var retained_objects: int = int(Performance.get_monitor(Performance.OBJECT_COUNT)) - base_objects
	var retained_bytes: int = OS.get_static_memory_usage() - base_bytes
	var local: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, _sample(LOCAL[0]))]
	var local_bytes: Array[PackedByteArray] = [PackedByteArray([LOCAL[0] & 255])]
	var delivered: int = 0
	var steps: int = 0
	while session.status().current_frame < FRAMES and steps < FRAMES * 4:
		steps += 1
		var current: int = session.status().current_frame
		if workload == "steady":
			for player: int in range(1, players):
				if session.receive_input(player, current, _sample(current + player)).code != Types.Code.OK:
					push_error("allocation path remote input rejected")
					return { }
		elif current >= delivered + _prediction_window - 1:
			for pending: int in range(_prediction_window):
				for player: int in range(1, players):
					if session.receive_input(player, delivered, _sample(delivered + player)).code != Types.Code.OK:
						push_error("allocation path remote input rejected")
						return { }
				delivered += 1
		meter.begin_frame()
		local[0].sample_frame = current
		var step: Driver.StepResult = driver.step_local(current, local_bytes) if byte_only else driver.step(current, local)
		if step == null or step.code != Types.Code.OK or step.frame_before != current or step.frame_after != current + 1:
			push_error("allocation path driver step failed: %s/%d/%s/%s" % [workload, players, str(byte_only), str(owned_read)])
			return { }
		step = null
	if session.status().current_frame != FRAMES:
		push_error("allocation path did not reach the last frame")
		return { }
	var expected: int = BASELINE[workload][players]
	if game.checksum != expected:
		push_error("allocation path checksum differs for %s/%d/%s/%s" % [workload, players, str(byte_only), str(owned_read)])
		return { }
	return {
		"players": players,
		"workload": workload,
		"api": "step_local" if byte_only else "step",
		"client_read": "owned" if owned_read else "reuse",
		"checksum": str(game.checksum),
		"retained_bytes": retained_bytes,
		"retained_objects": retained_objects,
		"required_storage_bytes": session._config.required_storage_bytes(),
		"meter": meter.report(),
	}


func _append_long_runs(rows: Array[Dictionary]) -> bool:
	for players: int in PLAYER_COUNTS:
		for repetition: int in range(LONG_RUN_REPEATS):
			var row: Dictionary = _long_run(players, repetition)
			if row.is_empty():
				return false
			rows.append(row)
	return true


func _long_run(players: int, repetition: int) -> Dictionary:
	var session: RefCounted = _session(players)
	var game: MeterGame = MeterGame.new(players, false)
	var driver: RefCounted = Driver.new(session, game)
	var live: LiveMemory = LiveMemory.new(QUEUE_CAPACITY)
	var local: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, 0, _sample(LOCAL[0]))]
	var delivered: int = 0
	var next_hold: int = LONG_RUN_HOLD_EVERY
	var hold_remaining: int = 0
	var stalls: int = 0
	var rollbacks: int = 0
	var steps: int = 0
	while session.status().current_frame < LONG_RUN_FRAMES and steps < LONG_RUN_FRAMES * 4:
		steps += 1
		var current: int = session.status().current_frame
		if current >= next_hold and hold_remaining == 0:
			hold_remaining = LONG_RUN_HOLD_ATTEMPTS
			next_hold = current + LONG_RUN_HOLD_EVERY
		if hold_remaining > 0:
			hold_remaining -= 1
		elif current >= delivered + _prediction_window - 1:
			for pending: int in range(_prediction_window):
				if delivered >= LONG_RUN_FRAMES:
					break
				for player: int in range(1, players):
					if session.receive_input(player, delivered, _sample(delivered + player)).code != Types.Code.OK:
						push_error("long-run remote input rejected")
						return { }
				delivered += 1
		local[0].sample_frame = current
		var step: Driver.StepResult = driver.step(current, local)
		if step.code == Types.Code.PREDICTION_STALL:
			stalls += 1
			continue
		if step.code != Types.Code.OK:
			push_error("long-run driver step failed: %d/%d code=%d" % [players, repetition, step.code])
			return { }
		step = null
		var completed: int = session.status().current_frame
		live.sample(completed)
	var stats: RefCounted = session.statistics()
	rollbacks = stats.rollback_count
	if session.status().current_frame != LONG_RUN_FRAMES or !live.contiguous or live.count != LONG_RUN_FRAMES - QUEUE_CAPACITY + 1:
		push_error("long-run workload %d/%d did not reach its expected sample count" % [players, repetition + 1])
		return { }
	if steps != LONG_RUN_STEPS or stalls != LONG_RUN_STALLS or rollbacks != LONG_RUN_ROLLBACKS or stats.max_rollback_depth != _prediction_window - 1:
		push_error(
			"long-run workload %d/%d schedule differs: steps=%d stalls=%d rollbacks=%d depth=%d" % [players, repetition + 1, steps, stalls, rollbacks, stats.max_rollback_depth]
		)
		return { }
	if game.checksum != LONG_RUN_CHECKSUMS[players]:
		push_error("long-run workload %d/%d checksum differs: %d" % [players, repetition + 1, game.checksum])
		return { }
	if live.last_bytes != live.first_bytes or live.last_objects != live.first_objects:
		push_error(
			"long-run workload %d/%d grew: bytes %d->%d objects %d->%d" % [players, repetition + 1, live.first_bytes, live.last_bytes, live.first_objects, live.last_objects]
		)
		return { }
	return {
		"players": players,
		"run": repetition + 1,
		"checksum": str(game.checksum),
		"steps": steps,
		"stalls": stalls,
		"rollbacks": rollbacks,
		"queue_wraps": LONG_RUN_FRAMES / QUEUE_CAPACITY,
		"live": live.report(),
	}
