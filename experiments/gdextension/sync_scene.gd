extends Node

const Scenarios = preload("res://scripts/native_sync_scenarios.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")


func _ready() -> void:
	var scenarios: Scenarios = Scenarios.new()
	var engine: Dictionary = Engine.get_version_info()
	var profile: String = Driver.Native.installed_profile()
	var passed: bool = OS.has_feature("web") and not profile.is_empty() and scenarios.run(PackedInt32Array([2, 8]))
	print(
		"FORTRESS_NATIVE_SYNC "
		+ JSON.stringify({ "passed": passed, "engine": engine["string"], "commit": engine["hash"], "profile": profile, "runs": scenarios.runs, "controls": scenarios.controls })
	)
