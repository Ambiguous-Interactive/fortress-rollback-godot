extends SceneTree

const Scenarios = preload("res://scripts/native_sync_scenarios.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")


func _initialize() -> void:
	if "--legacy-addon" in OS.get_cmdline_user_args():
		var game: Scenarios.CheckedGame = Scenarios.CheckedGame.new(2, Driver.Native.INPUT_BYTES)
		var driver: Driver = Driver.new()
		if (
			driver.configure_native(PackedInt32Array([0, 1]), game, game.snapshot_bytes()) != Types.Code.OK \
					or driver.configure_native_sync_test(2, game, game.snapshot_bytes()) != Types.Code.UNSUPPORTED \
					or driver.local_players() != PackedInt32Array([0])
			or not driver.uses_native_backend()
		):
			printerr("Legacy addon lost its attached peer driver")
			quit(1)
			return
		print("Legacy native addon refused sync and retained peer configuration")
		quit(0)
		return
	quit(0 if Scenarios.new().run(PackedInt32Array(range(2, 9))) else 1)
