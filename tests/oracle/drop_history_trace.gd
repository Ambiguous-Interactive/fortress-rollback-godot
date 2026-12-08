extends SceneTree

const Fixture = preload("res://tests/oracle/drop_history_fixture.gd")
const Context = preload("res://tests/runner/test_context.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")


func _initialize() -> void:
	var context: RefCounted = Context.new(1701)
	var status_control: int = -1
	var arguments: PackedStringArray = OS.get_cmdline_user_args()
	var inventory_loss: bool = arguments.has("--drop-first-inventory")
	var prepare_loss: bool = arguments.has("--drop-first-prepare")
	var unrouted_prepare: bool = arguments.has("--unrouted-prepare")
	var ack_loss: bool = arguments.has("--drop-first-ack")
	var commit_loss: bool = arguments.has("--drop-first-commit")
	var loss: bool = arguments.has("--drop-first-history")
	var corrupt: bool = arguments.has("--corrupt-interior-history")
	var multi: bool = arguments.has("--multi-row-history")
	var grouped: bool = arguments.has("--multiple-target-slots")
	var wrapped: bool = arguments.has("--wrapped-history")
	var unequal: bool = arguments.has("--unequal-exposure")
	if arguments.size() == 1 and arguments[0] in ["--drop-all-history", "--deliver-all-history"]:
		var mode: String = "timeout" if arguments[0] == "--drop-all-history" else "deliver"
		_report(context, Fixture.new().observe(context, -1, false, 4, false, 2, true, false, false, false, false, false, 0, mode))
		return
	var expected_arguments: int = int(inventory_loss) + int(prepare_loss) + int(unrouted_prepare) + int(ack_loss) + int(commit_loss) + int(loss) \
			+ int(multi) + int(corrupt) + int(grouped) + int(unequal) + int(wrapped)
	if (corrupt and not multi) or arguments.size() != expected_arguments:
		if arguments.size() != 2 or arguments[0] != "--observer-status" or arguments[1] not in ["none", "predicted", "unknown"]:
			printerr("drop history: unknown observer control")
			quit(2)
			return
		match arguments[1]:
			"none":
				status_control = Queue.Status.NONE
			"predicted":
				status_control = Queue.Status.PREDICTED
			"unknown":
				status_control = 42
	var result: Dictionary = Fixture.new().observe(
		context,
		status_control,
		loss,
		4 if multi else 1,
		corrupt,
		2 if grouped else 1,
		unequal,
		commit_loss,
		ack_loss,
		inventory_loss,
		\
		prepare_loss,
		unrouted_prepare,
		251 if wrapped else 0,
	)
	_report(context, result)


func _report(context: RefCounted, result: Dictionary) -> void:
	print("FORTRESS_DROP_HISTORY_RESULT " + JSON.stringify(result))
	quit(0 if context.failures.is_empty() else 1)
