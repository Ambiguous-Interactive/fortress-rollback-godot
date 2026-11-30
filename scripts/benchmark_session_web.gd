class_name FortressWebSessionBenchmark
extends "res://scripts/benchmark_session_hot_path.gd"

var _failure: String = ""


func _initialize() -> void:
	var web: bool = OS.has_feature("web")
	var report: Dictionary = _run(web)
	report["engine"] = Engine.get_version_info()
	report["release_web"] = web and not OS.is_debug_build()
	if not web:
		print("FORTRESS_SESSION_BENCHMARK " + JSON.stringify(report))
		quit(2 if report.has("failure") else 0)
		return
	var document: JavaScriptObject = JavaScriptBridge.get_interface("document")
	document.body.dataset.fortressBenchmark = JSON.stringify(report)


func _run(web: bool) -> Dictionary:
	var reports: Array[Dictionary] = []
	var report: Dictionary = {"reports": reports, "frames": FRAMES, "samples": SAMPLES, "warmups": 1, "profiles": SESSION_PROFILES}
	if web:
		report["initial_wasm_capacity_bytes"] = _wasm_capacity()
	for profile: String in SESSION_PROFILES:
		var checksums: Dictionary = _select_profile(profile)
		var workloads: Array[String] = ["steady"]
		if _prediction_window > 0:
			workloads.append("rollback")
		for players: int in PLAYER_COUNTS:
			for workload: String in workloads:
				var measurement: Dictionary = _measure(players, workload, checksums[workload][players], web)
				if measurement.has("failure"):
					return measurement
				measurement["profile"] = profile
				reports.append(measurement)
	return report


func _measure(players: int, workload: String, expected: int, web: bool) -> Dictionary:
	var samples: Array[int] = []
	var capacity: Array[int] = []
	for repetition: int in range(SAMPLES + 1):
		var run: Dictionary = _steady_run(players) if workload == "steady" else _rollback_run(players)
		var checksum: int = run.get("checksum", -1)
		if not _failure.is_empty() or checksum != expected:
			return {
				"failure": "%s/%d run %d: %s" % [
					workload, players, repetition,
					_failure if not _failure.is_empty() else "checksum differs from the published baseline",
				],
				"observed_checksum": str(checksum),
				"expected_checksum": str(expected),
			}
		if repetition > 0:
			samples.append(run["usec"])
		if web:
			capacity.append(_wasm_capacity())
	var measurement: Dictionary = _summary(samples, expected, FRAMES)
	# Keep the full 63-bit checksum across the JavaScript JSON boundary.
	measurement["checksum"] = str(expected)
	measurement["players"] = players
	measurement["workload"] = workload
	measurement["samples_us"] = samples
	if web:
		measurement["wasm_capacity_bytes"] = capacity
	return measurement


func _wasm_capacity() -> int:
	return int(JavaScriptBridge.eval("window.fortressWasmCapacity()"))


func _fail(reason: String) -> void:
	_failure = reason
