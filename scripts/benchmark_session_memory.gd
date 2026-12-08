extends "res://scripts/benchmark_session_hot_path.gd"

const MEMORY_SAMPLES: int = 3
const MEMORY_CONTROL_BYTES: int = 1024 * 1024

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
		if count == 0:
			first_bytes = last_bytes
			minimum_bytes = last_bytes
		count += 1
		minimum_bytes = mini(minimum_bytes, last_bytes)
		maximum_bytes = maxi(maximum_bytes, last_bytes)


	func report() -> Dictionary:
		return { "samples": count, "first_frame": first_frame, "first_bytes": first_bytes, "last_bytes": last_bytes, "min_bytes": minimum_bytes, "max_bytes": maximum_bytes }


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
	var peak_before: int = OS.get_static_memory_peak_usage()
	var profiles: Dictionary = SESSION_PROFILES if "--all-profiles" in OS.get_cmdline_user_args() else { "standard": SESSION_PROFILES["standard"] }
	for profile: String in profiles:
		if not _append_profile(profile, rows):
			return false
	var peak_after: int = OS.get_static_memory_peak_usage()
	var control: PackedByteArray = PackedByteArray()
	var before: int = OS.get_static_memory_usage()
	if control.resize(MEMORY_CONTROL_BYTES) != OK:
		push_error("failed to allocate the memory control")
		return false
	control.fill(255)
	var held: int = OS.get_static_memory_usage()
	control.clear()
	var released: int = OS.get_static_memory_usage()
	if held - before < MEMORY_CONTROL_BYTES or held - released < MEMORY_CONTROL_BYTES:
		push_error("Godot static memory counter missed the retained buffer: before=%d held=%d released=%d" % [before, held, released])
		return false
	var report: Dictionary = {
		"engine": Engine.get_version_info().string,
		"os": OS.get_name(),
		"os_version": OS.get_version(),
		"logical_cpus": OS.get_processor_count(),
		"frames": FRAMES,
		"profiles": profiles,
		"storage_budget_bytes": STORAGE_BUDGET_BYTES,
		"process_peak_before_bytes": peak_before,
		"process_peak_after_bytes": peak_after,
		"control": { "buffer_bytes": MEMORY_CONTROL_BYTES, "growth_bytes": held - before, "release_bytes": held - released },
		"reports": rows,
	}
	print(JSON.stringify(report))
	return true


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
