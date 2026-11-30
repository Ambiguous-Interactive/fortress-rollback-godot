class_name FortressWebSessionBenchmark
extends "res://scripts/benchmark_session_hot_path.gd"

var _failure: String = ""


func _initialize() -> void:
	var report: Dictionary = _run()
	report["engine"] = Engine.get_version_info()
	report["release_web"] = OS.has_feature("web") and not OS.is_debug_build()
	var document: JavaScriptObject = JavaScriptBridge.get_interface("document")
	document.body.dataset.fortressBenchmark = JSON.stringify(report)


func _run() -> Dictionary:
	var initial_capacity: int = _wasm_capacity()
	var reports: Array[Dictionary] = []
	for players: int in PLAYER_COUNTS:
		for workload: String in ["steady", "rollback"]:
			var samples: Array[int] = []
			var capacity: Array[int] = []
			var expected: int = BASELINE[workload][players]
			var checksum: int = -1
			for repetition: int in range(SAMPLES + 1):
				var run: Dictionary = _steady_run(players) if workload == "steady" else _rollback_run(players)
				checksum = run.get("checksum", -1)
				if not _failure.is_empty() or checksum != expected:
					return {
						"failure": "%s/%d run %d: %s" % [
							workload, players, repetition,
							_failure if not _failure.is_empty() else "checksum differs from the published baseline",
						],
						"observed_checksum": str(checksum),
						"expected_checksum": str(expected),
					}
				# The first completed run warms this workload and validates its checksum.
				if repetition > 0:
					samples.append(run["usec"])
				capacity.append(_wasm_capacity())
			var measurement: Dictionary = _summary(samples, checksum, FRAMES)
			# Keep the full 63-bit checksum across the JavaScript JSON boundary.
			measurement["checksum"] = str(checksum)
			measurement["players"] = players
			measurement["workload"] = workload
			measurement["samples_us"] = samples
			measurement["wasm_capacity_bytes"] = capacity
			reports.append(measurement)
	return {
		"reports": reports,
		"frames": FRAMES,
		"samples": SAMPLES,
		"warmups": 1,
		"window": WINDOW,
		"state_bytes": STATE_BYTES,
		"initial_wasm_capacity_bytes": initial_capacity,
	}


func _wasm_capacity() -> int:
	return int(JavaScriptBridge.eval("window.fortressWasmCapacity()"))


func _fail(reason: String) -> void:
	_failure = reason
