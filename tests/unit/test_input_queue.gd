extends RefCounted

# Value: protects=delay/prediction/ring ownership; fails_when=gap, episode or bounds drift;
# why_new=first production queue; seam=none
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"delay",
			"insertion",
			"prediction",
			"prediction_reentry",
			"repeat_last_after_prune",
			"ring",
			"validation",
			"ownership",
			"reclaim",
			"reclaim_delay",
			"frozen_delay",
			"released_freeze_cut",
			"certified_freeze",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"delay":
			_delay(context)
		"insertion":
			_insertion(context)
		"prediction":
			_prediction(context)
		"prediction_reentry":
			_prediction_reentry(context)
		"repeat_last_after_prune":
			_repeat_last_after_prune(context)
		"ring":
			_ring(context)
		"validation":
			_validation(context)
		"ownership":
			_ownership(context)
		"reclaim":
			_reclaim(context)
		"reclaim_delay":
			_reclaim_delay(context)
		"frozen_delay":
			_frozen_delay(context)
		"released_freeze_cut":
			_released_freeze_cut(context)
		"certified_freeze":
			_certified_freeze(context)
	context.finish()


func _delay(context: RefCounted) -> void:
	for delay: int in [0, 1, 3]:
		var queue: RefCounted = Queue.new()
		context.equal(queue.configure(8, PackedByteArray([6])), Queue.Code.OK, "configure")
		context.equal(queue.set_frame_delay(delay + 1), Queue.Code.OK, "initial delay")
		context.equal(queue.set_frame_delay(delay), Queue.Code.OK, "decrease before inputs")
		context.equal(queue.confirmed_input(0).code, Queue.Code.NO_CONFIRMED_INPUT, "setter alone stores no inputs")
		context.equal(queue.add_input(0, PackedByteArray([9])).frame, delay, "scheduled")
		for frame: int in range(delay):
			context.bytes_equal(queue.confirmed_input(frame).bytes, PackedByteArray([6]), frame, "neutral gap")
		context.bytes_equal(queue.confirmed_input(delay).bytes, PackedByteArray([9]), delay, "first actual at scheduled frame")
		context.equal(queue.set_frame_delay(delay), Queue.Code.OK, "same delay after input")
		context.equal(queue.confirmed_input(delay + 1).code, Queue.Code.NO_CONFIRMED_INPUT, "same delay inserts nothing")
		context.equal(queue.set_frame_delay(delay + 2), Queue.Code.OK, "increase")
		for frame: int in range(delay + 1, delay + 3):
			context.bytes_equal(queue.confirmed_input(frame).bytes, PackedByteArray([9]), frame, "repeat gap")
		context.equal(queue.set_frame_delay(delay), Queue.Code.DELAY_DECREASE_UNSUPPORTED, "decrease")
		context.equal(queue.add_input(1, PackedByteArray([7])).frame, delay + 3, "sample after increase")


# Value: protects=the pinned frozen delay no-op; fails_when=a delay write pads a disconnected queue;
# why_new=ordinary delay tests use live queues; seam=none
func _frozen_delay(context: RefCounted) -> void:
	for reclaim: bool in [false, true]:
		var queue: Queue = Queue.new()
		context.equal(queue.configure(4, PackedByteArray([0])), Queue.Code.OK, "configure short input history")
		context.equal(queue.set_frame_delay(1), Queue.Code.OK, "set the original delay")
		context.equal(queue.add_input(0, PackedByteArray([7])).frame, 1, "retain the first scheduled input")
		context.equal(queue.add_input(1, PackedByteArray([8])).frame, 2, "retain a distinct later input")
		context.equal(queue.freeze_at(1), Queue.Code.OK, "freeze on the earlier retained value")
		queue.reset_prediction()
		context.equal(queue.input(3).status, Queue.Status.DISCONNECTED, "the later frame is disconnected")
		for delay: int in [3, 2, 0, Queue.FRAME_MAX + 1]:
			var code: int = queue.set_frame_delay_with_reclaim_floor(delay, 1) if reclaim else queue.set_frame_delay(delay)
			context.equal(code, Queue.Code.OK, "ignore every delay change after freeze")
			context.equal(queue.frame_delay(), 1, "keep the delay from the live queue")
			context.equal(queue.retained_frame_range(), PackedInt64Array([0, 2]), "do not append or evict actual rows")
			context.equal(queue.retained_confirmed_input(2).bytes, PackedByteArray([8]), "preserve the previously accepted later row")
			context.equal(queue.input(3).bytes, PackedByteArray([7]), "repeat only the original frozen value")
			context.equal(queue.first_incorrect_frame(), -1, "the ignored change cannot create a new correction")
		context.equal(queue.freeze_at(0), Queue.Code.OK, "a second freeze is an idempotent no-op")
		context.equal(queue.first_incorrect_frame(), -1, "the refreeze creates no correction")
		context.equal(queue.input(3).bytes, PackedByteArray([7]), "the refreeze preserves the original frozen value")


# Value: protects=retained freeze cuts; fails_when=an old physical tag authorizes a rollback operation;
# why_new=ordinary raw lookups intentionally see older physical tags; seam=none
func _released_freeze_cut(context: RefCounted) -> void:
	var queue: Queue = Queue.new()
	context.equal(queue.configure(4, PackedByteArray([0])), Queue.Code.OK, "configure input history")
	for frame: int in range(3):
		context.equal(queue.add_input(frame, PackedByteArray([frame + 7])).frame, frame, "retain distinct actual inputs")
	context.equal(queue.discard_confirmed_frames(2), Queue.Code.OK, "release two rows before the ring wraps")
	context.equal(queue.confirmed_input(1).bytes, PackedByteArray([8]), "raw lookup still sees the stale tag")
	context.equal(queue.retained_confirmed_input(1).code, Queue.Code.BEFORE_RETAINED, "the stale tag is not recoverable")
	context.equal(queue.freeze_at(1), Queue.Code.NO_CONFIRMED_INPUT, "released history cannot authorize a freeze")
	context.equal(queue.first_incorrect_frame(), -1, "refusal preserves the correction marker")
	context.equal(queue.retained_frame_range(), PackedInt64Array([2, 2]), "refusal preserves the retained interval")
	context.equal(queue.freeze_at(2), Queue.Code.OK, "a retained cut still freezes")
	queue.reset_prediction()
	context.equal(queue.input(3).status, Queue.Status.DISCONNECTED, "the accepted cut disconnects the slot")
	context.equal(queue.input(3).bytes, PackedByteArray([9]), "the disconnected row repeats the retained cut")


# Value: protects=the certified frozen-input contract; fails_when=freeze_with_value accepts bad input, loses ownership, or the frozen tail disagrees;
# why_new=no unit case called freeze_with_value, simulated_input or retained_simulated_input; seam=none
func _certified_freeze(context: RefCounted) -> void:
	_certified_freeze_refusals(context)
	_certified_freeze_retained_cut(context)
	_certified_freeze_released_cut(context)
	_certified_freeze_wrapped_cut(context)
	_certified_freeze_marker(context)


func _certified_refusal_queue() -> Queue:
	var queue: Queue = Queue.new()
	queue.configure(4, PackedByteArray([0, 0]))
	queue.add_input(0, PackedByteArray([7, 7]))
	queue.input(2)
	queue.add_input(1, PackedByteArray([8, 8]))
	queue.add_input(2, PackedByteArray([9, 9]))
	queue.add_input(3, PackedByteArray([10, 10]))
	queue.discard_confirmed_frames(1)
	return queue


func _certified_freeze_refusals(context: RefCounted) -> void:
	var unconfigured: Queue = Queue.new()
	context.equal(unconfigured.freeze_with_value(0, PackedByteArray([1])), Queue.Code.NOT_CONFIGURED, "unconfigured certified freeze is refused")
	context.equal(unconfigured.first_incorrect_frame(), -1, "unconfigured refusal preserves the correction marker")
	context.equal(unconfigured.retained_frame_range(), PackedInt64Array(), "unconfigured refusal keeps the retained interval empty")
	context.equal(unconfigured.simulated_input(0).code, Queue.Code.NOT_CONFIGURED, "unconfigured refusal leaves the queue unfrozen")
	context.equal(unconfigured.configure(4, PackedByteArray([0, 0])), Queue.Code.OK, "configure after the unconfigured refusal")
	context.equal(unconfigured.input(0).status, Queue.Status.PREDICTED, "unconfigured refusal leaves a normal queue")

	var rows: Array[Dictionary] = [
		{ "label": "negative frame", "frame": -1, "bytes": PackedByteArray([5, 5]), "expected": Queue.Code.FRAME_RANGE },
		{ "label": "frame past maximum", "frame": Queue.FRAME_MAX + 1, "bytes": PackedByteArray([5, 5]), "expected": Queue.Code.FRAME_RANGE },
		{ "label": "empty width", "frame": 2, "bytes": PackedByteArray(), "expected": Queue.Code.INPUT_WIDTH },
		{ "label": "short width", "frame": 2, "bytes": PackedByteArray([5]), "expected": Queue.Code.INPUT_WIDTH },
		{ "label": "long width", "frame": 2, "bytes": PackedByteArray([5, 5, 5]), "expected": Queue.Code.INPUT_WIDTH },
		{ "label": "unreceived cut", "frame": 4, "bytes": PackedByteArray([5, 5]), "expected": Queue.Code.NO_CONFIRMED_INPUT },
	]
	for row: Dictionary in rows:
		var label: String = row["label"]
		var queue: Queue = _certified_refusal_queue()
		context.equal(queue.first_incorrect_frame(), 1, label + " fixture has a pending correction")
		context.equal(queue.retained_frame_range(), PackedInt64Array([1, 3]), label + " fixture retains frames one through three")
		var bytes: PackedByteArray = row["bytes"]
		var code: int = queue.freeze_with_value(row["frame"], bytes)
		context.equal(code, row["expected"], label + " refusal code")
		context.equal(queue.first_incorrect_frame(), 1, label + " refusal preserves the correction marker")
		context.equal(queue.retained_frame_range(), PackedInt64Array([1, 3]), label + " refusal preserves the retained interval")
		for frame: int in range(1, 4):
			context.bytes_equal(queue.retained_confirmed_input(frame).bytes, PackedByteArray([frame + 7, frame + 7]), frame, label + " refusal preserves retained row")
		var accepted: int = queue.freeze_with_value(2, PackedByteArray([99, 99]))
		context.equal(accepted, Queue.Code.OK, label + " refusal leaves a later valid freeze accepted")
		context.equal(queue.retained_simulated_input(3).status, Queue.Status.DISCONNECTED, label + " accepted freeze disconnects the next frame")
		context.bytes_equal(queue.retained_simulated_input(3).bytes, PackedByteArray([99, 99]), 3, label + " accepted freeze stores the sentinel value")
		context.equal(queue.retained_simulated_input(2).status, Queue.Status.CONFIRMED, label + " accepted freeze keeps the cut frame confirmed")
		context.bytes_equal(queue.retained_simulated_input(2).bytes, PackedByteArray([9, 9]), 2, label + " accepted freeze keeps the cut frame actual bytes")


func _certified_freeze_retained_cut(context: RefCounted) -> void:
	var queue: Queue = Queue.new()
	context.equal(queue.configure(4, PackedByteArray([0, 0])), Queue.Code.OK, "configure the retained certified cut queue")
	for frame: int in range(4):
		context.equal(queue.add_input(frame, PackedByteArray([frame + 7, frame + 7])).frame, frame, "accept the retained actual row")
	var certified: PackedByteArray = PackedByteArray([42, 42])
	context.equal(queue.freeze_with_value(2, certified), Queue.Code.OK, "freeze at a retained row with the certified tail value")
	context.equal(queue.first_incorrect_frame(), 3, "freezing before the latest added row marks the first affected frame")
	certified[0] = 99
	for frame: int in range(3):
		var actual: PackedByteArray = PackedByteArray([frame + 7, frame + 7])
		_expect_confirmed(context, queue.confirmed_input(frame), frame, actual, "retained cut confirmed_input")
		_expect_confirmed(context, queue.retained_confirmed_input(frame), frame, actual, "retained cut retained_confirmed_input")
		_expect_confirmed(context, queue.simulated_input(frame), frame, actual, "retained cut simulated_input")
		_expect_confirmed(context, queue.retained_simulated_input(frame), frame, actual, "retained cut retained_simulated_input")
	_expect_confirmed(context, queue.confirmed_input(3), 3, PackedByteArray([10, 10]), "later raw row confirmed_input")
	_expect_confirmed(context, queue.retained_confirmed_input(3), 3, PackedByteArray([10, 10]), "later raw row retained_confirmed_input")
	_expect_disconnected(context, queue.simulated_input(3), 3, PackedByteArray([42, 42]), "later raw row simulated_input disconnected")
	_expect_disconnected(context, queue.retained_simulated_input(3), 3, PackedByteArray([42, 42]), "later raw row retained_simulated_input disconnected")
	context.equal(queue.confirmed_input(4).code, Queue.Code.NO_CONFIRMED_INPUT, "future raw row confirmed_input refused")
	context.equal(queue.retained_confirmed_input(4).code, Queue.Code.NO_CONFIRMED_INPUT, "future raw row retained_confirmed_input refused")
	_expect_disconnected(context, queue.simulated_input(4), 4, PackedByteArray([42, 42]), "future frame simulated_input disconnected")
	_expect_disconnected(context, queue.retained_simulated_input(4), 4, PackedByteArray([42, 42]), "future frame retained_simulated_input disconnected")
	context.equal(queue.freeze_with_value(0, PackedByteArray([77, 77])), Queue.Code.OK, "second certified freeze is idempotent")
	context.equal(queue.first_incorrect_frame(), 3, "idempotent second freeze preserves the correction marker")
	_expect_disconnected(context, queue.retained_simulated_input(4), 4, PackedByteArray([42, 42]), "second freeze keeps the first certified value")
	queue.reset_prediction()
	_expect_disconnected(context, queue.input(3), 3, PackedByteArray([42, 42]), "frozen input past the cut reports disconnected")
	_expect_confirmed(context, queue.input(2), 2, PackedByteArray([9, 9]), "frozen input at the cut keeps actual history")
	var ignored: Queue.Result = queue.add_input(4, PackedByteArray([55, 55]))
	context.equal(ignored.code, Queue.Code.OK, "frozen add_input is ignored")
	context.equal(ignored.frame, 2, "frozen add_input reports the frozen frame")
	context.equal(queue.add_input(4, PackedByteArray([55])).code, Queue.Code.INPUT_WIDTH, "frozen add_input still validates width")
	context.equal(queue.add_input(-1, PackedByteArray([55, 55])).code, Queue.Code.FRAME_RANGE, "frozen add_input still validates frame")
	var backfill: Array[PackedByteArray] = [PackedByteArray([55, 55])]
	context.equal(queue.validate_missing_backfill(4, backfill, 0), Queue.Code.OUT_OF_ORDER, "frozen validate_missing_backfill refuses rows")
	context.equal(queue.install_missing_backfill(4, backfill, 0), Queue.Code.OUT_OF_ORDER, "frozen install_missing_backfill refuses rows")
	var empty: Array[PackedByteArray] = []
	context.equal(queue.validate_missing_backfill(4, empty, 0), Queue.Code.OK, "frozen validate_missing_backfill accepts an empty chunk")
	context.equal(queue.install_missing_backfill(4, empty, 0), Queue.Code.OK, "frozen install_missing_backfill ignores an empty chunk")
	context.equal(queue.retained_frame_range(), PackedInt64Array([0, 3]), "frozen backfill and add preserve the retained interval")
	context.equal(queue.confirmed_input(4).code, Queue.Code.NO_CONFIRMED_INPUT, "frozen add_input and backfill append no row")
	_expect_disconnected(context, queue.simulated_input(4), 4, PackedByteArray([42, 42]), "ignored add preserves the certified tail")


func _certified_freeze_released_cut(context: RefCounted) -> void:
	var queue: Queue = Queue.new()
	context.equal(queue.configure(4, PackedByteArray([0, 0])), Queue.Code.OK, "configure the released certified cut queue")
	for frame: int in range(3):
		context.equal(queue.add_input(frame, PackedByteArray([frame + 7, frame + 7])).frame, frame, "accept the pre-release actual row")
	context.equal(queue.discard_confirmed_frames(2), Queue.Code.OK, "release rows before the certified cut")
	context.equal(queue.retained_frame_range(), PackedInt64Array([2, 2]), "discard leaves only the newest retained row")
	context.equal(queue.freeze_at(1), Queue.Code.NO_CONFIRMED_INPUT, "freeze_at still refuses the released cut")
	context.equal(queue.first_incorrect_frame(), -1, "refused freeze_at preserves the correction marker")
	var certified: PackedByteArray = PackedByteArray([42, 42])
	context.equal(queue.freeze_with_value(1, certified), Queue.Code.OK, "certified freeze accepts the released cut")
	context.equal(queue.first_incorrect_frame(), 2, "released certified freeze marks the first affected frame")
	certified[0] = 99
	context.equal(queue.confirmed_input(1).code, Queue.Code.OK, "released cut raw lookup still sees the stale tag")
	_expect_confirmed(context, queue.confirmed_input(1), 1, PackedByteArray([8, 8]), "released cut confirmed_input keeps the physical tag")
	context.equal(queue.retained_confirmed_input(1).code, Queue.Code.BEFORE_RETAINED, "released cut retained_confirmed_input refuses the stale tag")
	_expect_confirmed(context, queue.simulated_input(1), 1, PackedByteArray([8, 8]), "released cut simulated_input keeps the physical cut tag")
	context.equal(queue.retained_simulated_input(1).code, Queue.Code.BEFORE_RETAINED, "released cut retained_simulated_input refuses the stale tag")
	_expect_confirmed(context, queue.confirmed_input(2), 2, PackedByteArray([9, 9]), "released cut later raw row confirmed_input")
	_expect_confirmed(context, queue.retained_confirmed_input(2), 2, PackedByteArray([9, 9]), "released cut later raw row retained_confirmed_input")
	_expect_disconnected(context, queue.simulated_input(2), 2, PackedByteArray([42, 42]), "released cut later row simulated_input disconnected")
	_expect_disconnected(context, queue.retained_simulated_input(2), 2, PackedByteArray([42, 42]), "released cut later row retained_simulated_input disconnected")
	_expect_disconnected(context, queue.simulated_input(3), 3, PackedByteArray([42, 42]), "released cut future simulated_input disconnected")
	_expect_disconnected(context, queue.retained_simulated_input(3), 3, PackedByteArray([42, 42]), "released cut future retained_simulated_input disconnected")
	context.equal(queue.freeze_with_value(2, PackedByteArray([77, 77])), Queue.Code.OK, "released cut second freeze is idempotent")
	context.equal(queue.first_incorrect_frame(), 2, "released cut second freeze preserves the correction marker")
	_expect_disconnected(context, queue.retained_simulated_input(2), 2, PackedByteArray([42, 42]), "released cut second freeze keeps the first value")
	_expect_confirmed(context, queue.confirmed_input(2), 2, PackedByteArray([9, 9]), "released cut second freeze keeps raw history")
	queue.reset_prediction()
	context.equal(queue.input(1).code, Queue.Code.BEFORE_RETAINED, "frozen input at a released cut refuses the stale tag")
	_expect_disconnected(context, queue.input(2), 2, PackedByteArray([42, 42]), "frozen input past the released cut reports disconnected")
	_expect_disconnected(context, queue.input(3), 3, PackedByteArray([42, 42]), "frozen future input reports disconnected")


func _certified_freeze_wrapped_cut(context: RefCounted) -> void:
	var queue: Queue = Queue.new()
	context.equal(queue.configure(3, PackedByteArray([0, 0])), Queue.Code.OK, "configure the wrapped certified cut queue")
	for frame: int in range(3):
		context.equal(queue.add_input(frame, PackedByteArray([frame + 7, frame + 7])).frame, frame, "accept the initial ring row")
	context.equal(queue.discard_confirmed_frames(1), Queue.Code.OK, "release the slot to wrap")
	context.equal(queue.add_input(3, PackedByteArray([10, 10])).frame, 3, "wrap the ring over the cut row")
	context.equal(queue.retained_frame_range(), PackedInt64Array([1, 3]), "the wrapped cut is not retained")
	context.equal(queue.confirmed_input(0).code, Queue.Code.NO_CONFIRMED_INPUT, "the wrapped cut tag is overwritten")
	context.equal(queue.freeze_at(0), Queue.Code.NO_CONFIRMED_INPUT, "freeze_at refuses a wrapped-away cut")
	context.equal(queue.first_incorrect_frame(), -1, "wrapped freeze_at refusal preserves the correction marker")
	context.equal(queue.freeze_with_value(0, PackedByteArray([42, 42])), Queue.Code.OK, "certified freeze accepts a wrapped-away cut")
	context.equal(queue.retained_confirmed_input(0).code, Queue.Code.BEFORE_RETAINED, "wrapped cut retained_confirmed_input refuses the cut")
	context.equal(queue.retained_simulated_input(0).code, Queue.Code.BEFORE_RETAINED, "wrapped cut retained_simulated_input refuses the cut")
	context.equal(queue.simulated_input(0).code, Queue.Code.NO_CONFIRMED_INPUT, "wrapped cut simulated_input uses raw lookup")
	for frame: int in range(1, 4):
		var actual: PackedByteArray = PackedByteArray([frame + 7, frame + 7])
		_expect_confirmed(context, queue.confirmed_input(frame), frame, actual, "wrapped later raw row confirmed_input")
		_expect_confirmed(context, queue.retained_confirmed_input(frame), frame, actual, "wrapped later raw row retained_confirmed_input")
		_expect_disconnected(context, queue.simulated_input(frame), frame, PackedByteArray([42, 42]), "wrapped later row simulated_input disconnected")
		_expect_disconnected(context, queue.retained_simulated_input(frame), frame, PackedByteArray([42, 42]), "wrapped later row retained_simulated_input disconnected")
	queue.reset_prediction()
	context.equal(queue.input(0).code, Queue.Code.BEFORE_RETAINED, "frozen input below the wrapped retained bound refused")
	for frame: int in range(1, 4):
		_expect_disconnected(context, queue.input(frame), frame, PackedByteArray([42, 42]), "frozen input past the wrapped cut disconnected")


func _certified_freeze_marker(context: RefCounted) -> void:
	var rows: Array[Dictionary] = [
		{ "label": "last added past the cut", "cut": 1, "last_added": 2, "last_requested": -1, "existing": -1, "expected": 2 },
		{ "label": "last requested past the cut", "cut": 1, "last_added": 1, "last_requested": 2, "existing": -1, "expected": 2 },
		{ "label": "requests only reach the cut", "cut": 1, "last_added": 1, "last_requested": 1, "existing": -1, "expected": -1 },
		{ "label": "earlier pending correction preserved", "cut": 1, "last_added": 2, "last_requested": 2, "existing": 1, "expected": 1 },
		{ "label": "later pending correction minimized", "cut": 1, "last_added": 4, "last_requested": 4, "existing": 4, "expected": 2 },
		{ "label": "pending correction at the cut preserved", "cut": 1, "last_added": 1, "last_requested": 1, "existing": 1, "expected": 1 },
	]
	for row: Dictionary in rows:
		var label: String = row["label"]
		var queue: Queue = _certified_marker_queue(row)
		context.equal(queue.first_incorrect_frame(), row["existing"], label + " fixture establishes its correction")
		context.equal(queue.freeze_with_value(row["cut"], PackedByteArray([42, 42])), Queue.Code.OK, label + " freeze succeeds")
		context.equal(queue.first_incorrect_frame(), row["expected"], label + " sets the correction marker")


func _certified_marker_queue(row: Dictionary) -> Queue:
	var last_added: int = row["last_added"]
	var last_requested: int = row["last_requested"]
	var existing: int = row["existing"]
	var queue: Queue = Queue.new()
	queue.configure(8, PackedByteArray([0, 0]))
	if existing == 4:
		queue.add_input(0, PackedByteArray([7, 7]))
		queue.input(4)
		for frame: int in range(1, 4):
			queue.add_input(frame, PackedByteArray([7, 7]))
		queue.add_input(4, PackedByteArray([8, 8]))
		return queue
	if existing == 1 and last_added == 2:
		queue.add_input(0, PackedByteArray([7, 7]))
		queue.input(2)
		queue.add_input(1, PackedByteArray([8, 8]))
		queue.add_input(2, PackedByteArray([9, 9]))
		return queue
	if existing == 1:
		queue.add_input(0, PackedByteArray([7, 7]))
		queue.input(1)
		queue.add_input(1, PackedByteArray([8, 8]))
		return queue
	for frame: int in range(last_added + 1):
		queue.add_input(frame, PackedByteArray([frame + 7, frame + 7]))
	if last_requested >= 0:
		queue.input(last_requested)
	return queue


func _expect_confirmed(context: RefCounted, result: Queue.Result, frame: int, expected: PackedByteArray, label: String) -> void:
	context.equal(result.code, Queue.Code.OK, label + " code")
	context.equal(result.status, Queue.Status.CONFIRMED, label + " status")
	context.bytes_equal(result.bytes, expected, frame, label + " bytes")


func _expect_disconnected(context: RefCounted, result: Queue.Result, frame: int, expected: PackedByteArray, label: String) -> void:
	context.equal(result.code, Queue.Code.OK, label + " code")
	context.equal(result.status, Queue.Status.DISCONNECTED, label + " status")
	context.bytes_equal(result.bytes, expected, frame, label + " bytes")


# Value: protects=accepted delayed bytes and next frame; fails_when=a resend replaces bytes or advances the queue; why_new=validation checks return codes; seam=none
func _insertion(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	queue.configure(4, PackedByteArray([0]))
	queue.set_frame_delay(1)
	context.equal(queue.add_input(0, PackedByteArray([7])).frame, 1, "first delayed submission")
	for value: int in [7, 9]:
		context.equal(queue.add_input(0, PackedByteArray([value])).code, Queue.Code.OUT_OF_ORDER, "repeated sample rejected")
		context.bytes_equal(queue.confirmed_input(1).bytes, PackedByteArray([7]), 1, "repeated sample preserves first bytes")
	context.equal(queue.add_input(1, PackedByteArray([8])).frame, 2, "next sequential sample accepted")
	context.bytes_equal(queue.confirmed_input(2).bytes, PackedByteArray([8]), 2, "next sequential bytes stored")


func _prediction(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	queue.configure(8, PackedByteArray([0]))
	context.equal(queue.input(4).status, Queue.Status.PREDICTED, "virgin predicts future")
	queue.add_input(0, PackedByteArray([9]))
	context.equal(queue.first_incorrect_frame(), 0, "episode starts earliest missing")
	context.equal(queue.input(0).code, Queue.Code.PREDICTION_MISMATCH, "refuse even confirmed reads")
	context.equal(queue.confirmed_input(0).code, Queue.Code.OK, "confirmed bypasses mismatch")
	queue.reset_prediction()
	context.equal(queue.first_incorrect_frame(), -1, "reset mismatch")
	context.equal(queue.input(0).status, Queue.Status.CONFIRMED, "reset reads actual")
	context.bytes_equal(queue.input(3).bytes, PackedByteArray([9]), 3, "repeat latest")
	queue.add_input(1, PackedByteArray([9]))
	context.equal(queue.input(1).status, Queue.Status.PREDICTED, "episode stays frozen for confirmed query")
	queue.add_input(2, PackedByteArray([8]))
	queue.add_input(3, PackedByteArray([7]))
	context.equal(queue.first_incorrect_frame(), 2, "earliest mismatch preserved")
	queue.reset_prediction()
	context.bytes_equal(queue.input(4).bytes, PackedByteArray([7]), 4, "reset refreshes base")
	queue.add_input(4, PackedByteArray([7]))
	context.equal(queue.input(4).status, Queue.Status.CONFIRMED, "matching last requested ends episode")


# Value: protects=prediction reentry; fails_when=a final match clears the earlier mismatch; why_new=existing mismatch ends with a differing arrival; seam=none
func _prediction_reentry(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	var repeated: PackedByteArray = PackedByteArray([10])
	queue.configure(8, PackedByteArray([0]))
	for frame: int in range(3):
		queue.add_input(frame, repeated)
	for frame: int in range(3, 7):
		context.bytes_equal(queue.input(frame).bytes, repeated, frame, "initial frozen prediction")
	queue.reset_prediction()
	var reentry: RefCounted = queue.input(6)
	context.equal(reentry.status, Queue.Status.PREDICTED, "reentry skips earlier missing frames")
	context.bytes_equal(reentry.bytes, repeated, 6, "reentry uses last actual bytes")
	var arrivals: PackedByteArray = PackedByteArray([10, 42, 10, 10])
	for index: int in range(arrivals.size()):
		var frame: int = 3 + index
		context.equal(queue.add_input(frame, PackedByteArray([arrivals[index]])).frame, frame, "missing row accepted in order")
	context.equal(queue.first_incorrect_frame(), 4, "matching final arrival preserves earlier mismatch")
	context.equal(queue.input(6).code, Queue.Code.PREDICTION_MISMATCH, "matching final arrival still needs rollback")
	context.bytes_equal(queue.confirmed_input(4).bytes, PackedByteArray([42]), 4, "actual correction remains available")
	queue.reset_prediction()
	context.equal(queue.first_incorrect_frame(), -1, "reset clears the repaired episode")
	context.bytes_equal(queue.input(4).bytes, PackedByteArray([42]), 4, "resimulation reads corrected bytes")


# Value: protects=distant prediction across pruning and wrap; fails_when=neutral or stale bytes replace latest actual;
# why_new=the archived one-byte regression and retained-count boundaries lack direct assertions; seam=none
func _repeat_last_after_prune(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	context.equal(queue.configure(128, PackedByteArray([0])), Queue.Code.OK, "archived queue configured")
	context.equal(queue.add_input(0, PackedByteArray([1])).frame, 0, "archived actual accepted")
	_expect_repeat_last(context, queue, 6, PackedByteArray([1]), "archived count=1 last_value=1")

	for count: int in [1, 2, 7, 20]:
		var capacity: int = count + 1
		for last_value: int in [0, 1, 127, 128, 255]:
			var older: PackedByteArray = PackedByteArray([last_value ^ 0x55])
			var latest: PackedByteArray = PackedByteArray([last_value])
			for first: int in [1, 2 * capacity + 2]:
				var last: int = first + count - 1
				var label: String = "count=%d last_value=%d first=%d" % [count, last_value, first]
				context.equal(queue.configure(capacity, PackedByteArray([0])), Queue.Code.OK, label + " queue configured")
				for frame: int in range(first):
					context.equal(queue.add_input(frame, older).frame, frame, label + " warmup accepted")
					context.equal(queue.discard_confirmed_frames(frame), Queue.Code.OK, label + " warmup pruned")
				for frame: int in range(first, last):
					context.equal(queue.add_input(frame, older).frame, frame, label + " earlier actual accepted")
				context.equal(queue.add_input(last, latest).frame, last, label + " latest actual accepted")
				context.equal(queue.discard_confirmed_frames(first), Queue.Code.OK, label + " history pruned")
				context.equal(queue.retained_frame_range(), PackedInt64Array([first, last]), label + " exact retained range")
				context.equal(queue.retained_confirmed_input(first - 1).code, Queue.Code.BEFORE_RETAINED, label + " excludes older input")
				context.bytes_equal(queue.retained_confirmed_input(last).bytes, latest, last, label + " retains latest actual")
				_expect_repeat_last(context, queue, last + 6, latest, label)


func _expect_repeat_last(context: RefCounted, queue: RefCounted, frame: int, latest: PackedByteArray, label: String) -> void:
	var prediction: Queue.Result = queue.input(frame)
	context.equal(prediction.code, Queue.Code.OK, label + " read succeeded")
	context.equal(prediction.frame, frame, label + " distant frame")
	context.equal(prediction.status, Queue.Status.PREDICTED, label + " distant frame predicted")
	context.bytes_equal(prediction.bytes, latest, frame, label + " repeats latest actual")


func _ring(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	queue.configure(3, PackedByteArray([0]))
	for frame: int in range(3):
		context.equal(queue.add_input(frame, PackedByteArray([frame])).code, Queue.Code.OK, "fill")
	context.equal(queue.add_input(3, PackedByteArray([3])).code, Queue.Code.CAPACITY, "full rejects")
	queue.input(1)
	queue.discard_confirmed_frames(3)
	context.equal(queue.input(0).code, Queue.Code.BEFORE_RETAINED, "discard evicts older logical input")
	context.bytes_equal(queue.input(1).bytes, PackedByteArray([1]), 1, "discard preserves last requested input")
	context.equal(queue.confirmed_input(0).code, Queue.Code.OK, "physical tag until overwritten")
	context.equal(queue.add_input(3, PackedByteArray([3])).code, Queue.Code.OK, "retry after discard")
	context.equal(queue.confirmed_input(0).code, Queue.Code.NO_CONFIRMED_INPUT, "overwritten tag")
	queue.reset_prediction()
	queue.discard_confirmed_frames(100)
	for frame: int in range(4, 7):
		context.equal(queue.add_input(frame, PackedByteArray([frame])).code, Queue.Code.OK, "wrap")
		queue.reset_prediction()
		queue.discard_confirmed_frames(frame)
		context.bytes_equal(queue.input(frame).bytes, PackedByteArray([frame]), frame, "wrapped tag")


func _validation(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	context.equal(queue.input(0).code, Queue.Code.NOT_CONFIGURED, "unconfigured")
	for capacity: int in [-1, 0, 1, 2147483647]:
		context.equal(queue.configure(capacity, PackedByteArray([0])), Queue.Code.INVALID_CONFIGURATION, "capacity bounds")
	context.equal(queue.configure(4, PackedByteArray()), Queue.Code.INVALID_CONFIGURATION, "zero width")
	var wide: PackedByteArray = PackedByteArray()
	wide.resize(Queue.MAX_INPUT_BYTES + 1)
	context.equal(queue.configure(2, wide), Queue.Code.INVALID_CONFIGURATION, "width allocation limit")
	wide.resize(Queue.MAX_INPUT_BYTES)
	context.equal(queue.configure(Queue.MAX_CAPACITY, wide), Queue.Code.INVALID_CONFIGURATION, "total allocation limit")
	queue.configure(4, PackedByteArray([0]))
	context.equal(queue.input(Queue.FRAME_MAX).status, Queue.Status.PREDICTED, "last public frame")
	context.equal(queue.add_input(Queue.FRAME_MAX, PackedByteArray([0])).code, Queue.Code.CAPACITY, "huge initial gap bounded")
	context.equal(queue.first_incorrect_frame(), -1, "rejected gap preserves prediction")
	queue.reset_prediction()
	for frame: int in [-2, -1, 2147483648, 9223372036854775807]:
		context.equal(queue.add_input(frame, PackedByteArray([1])).code, Queue.Code.FRAME_RANGE, "add range")
		context.equal(queue.input(frame).code, Queue.Code.FRAME_RANGE, "read range")
		context.equal(queue.confirmed_input(frame).code, Queue.Code.FRAME_RANGE, "confirmed range")
	context.equal(queue.discard_confirmed_frames(-1), Queue.Code.OK, "null discard")
	context.equal(queue.add_input(0, PackedByteArray()).code, Queue.Code.INPUT_WIDTH, "width")
	context.equal(queue.add_input(4, PackedByteArray([1])).code, Queue.Code.CAPACITY, "initial gap atomic")
	context.equal(queue.add_input(0, PackedByteArray([1])).frame, 0, "retry after initial rejection")
	for frame: int in [0, 2]:
		context.equal(queue.add_input(frame, PackedByteArray([1])).code, Queue.Code.OUT_OF_ORDER, "duplicate/skipped")
	for delay: int in [-1, 4, 9223372036854775807]:
		context.equal(queue.set_frame_delay(delay), Queue.Code.INVALID_CONFIGURATION, "delay bounds")
	queue.add_input(1, PackedByteArray([2]))
	queue.add_input(2, PackedByteArray([3]))
	context.equal(queue.set_frame_delay(2), Queue.Code.CAPACITY, "setter atomic")
	context.equal(queue.frame_delay(), 0, "setter preserves delay")
	context.equal(queue.confirmed_input(3).code, Queue.Code.NO_CONFIRMED_INPUT, "no partial fill")
	context.equal(queue.add_input(3, PackedByteArray([4])).frame, 3, "delay unchanged on rejection")
	context.equal(queue.configure(1, PackedByteArray([0])), Queue.Code.INVALID_CONFIGURATION, "invalid reconfigure")
	context.bytes_equal(queue.confirmed_input(3).bytes, PackedByteArray([4]), 3, "state survives invalid reconfigure")


func _ownership(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	var neutral: PackedByteArray = PackedByteArray([0, 1])
	queue.configure(4, neutral)
	neutral[0] = 99
	context.bytes_equal(queue.input(0).bytes, PackedByteArray([0, 1]), 0, "neutral ownership")
	queue.reset_prediction()
	var submitted: PackedByteArray = PackedByteArray([2, 3])
	queue.add_input(0, submitted)
	submitted[0] = 99
	var returned: RefCounted = queue.input(0)
	returned.bytes[0] = 99
	context.bytes_equal(queue.confirmed_input(0).bytes, PackedByteArray([2, 3]), 0, "submit/read ownership")
	var prediction: RefCounted = queue.input(1)
	prediction.bytes[0] = 99
	context.bytes_equal(queue.input(2).bytes, PackedByteArray([2, 3]), 2, "prediction ownership")

	# Native slot replacement must preserve ownership across wide samples, wrap and the rollback floor.
	for width: int in [1, 8, 32, 256]:
		var source: PackedByteArray = PackedByteArray()
		source.resize(width)
		source.fill(7)
		var expected: PackedByteArray = source.duplicate()
		queue.configure(3, source)
		for frame: int in range(3):
			context.equal(queue.add_input(frame, source).code, Queue.Code.OK, "wide owned append")
		var retained: RefCounted = queue.confirmed_input(0)
		source.fill(99)
		context.bytes_equal(queue.input(3).bytes, expected, 3, "latest actual owns submitted bytes")
		context.equal(queue.add_input_with_reclaim_floor(3, expected, 0).code, Queue.Code.OK, "wide ring wraps")
		retained.bytes.fill(88)
		expected.fill(77)
		var seven: PackedByteArray = PackedByteArray()
		seven.resize(width)
		seven.fill(7)
		context.bytes_equal(queue.retained_confirmed_input(0).bytes, seven, 0, "reclaimed floor owns old slot")
		context.bytes_equal(queue.confirmed_input(3).bytes, seven, 3, "wrapped slot owns new submission")
		queue.reset_prediction()
		context.bytes_equal(queue.input(4).bytes, seven, 4, "wrapped latest prediction owns bytes")


# Value: protects=global floor history and frozen episode; fails_when=local progress evicts floor; why_new=ordinary full ring rejects; seam=none
func _reclaim(context: RefCounted) -> void:
	for capacity: int in [3, 4]:
		var queue: RefCounted = Queue.new()
		queue.configure(capacity, PackedByteArray([0]))
		queue.add_input(0, PackedByteArray([1]))
		queue.add_input(1, PackedByteArray([1]))
		queue.input(capacity)
		for frame: int in range(2, capacity + 1):
			context.equal(queue.add_input_with_reclaim_floor(frame, PackedByteArray([frame]), 1).code, Queue.Code.OK, "global floor append")
		context.equal(queue.confirmed_input(0).code, Queue.Code.NO_CONFIRMED_INPUT, "below-floor eviction is not kept in the side slot")
		context.equal(queue.retained_frame_range(), PackedInt64Array([1, capacity]), "range starts at the ring after below-floor eviction")
		var next_frame: int = capacity + 1
		context.equal(queue.add_input_with_reclaim_floor(next_frame, PackedByteArray([next_frame]), 1).code, Queue.Code.OK, "append evicts the exact floor")
		context.equal(queue.retained_frame_range(), PackedInt64Array([1, next_frame]), "range includes the contiguous side slot")
		context.equal(queue.first_incorrect_frame(), 2, "local mismatch later than global floor")
		context.equal(queue.input(1).code, Queue.Code.PREDICTION_MISMATCH, "floor does not bypass mismatch")
		context.bytes_equal(queue.retained_confirmed_input(1).bytes, PackedByteArray([1]), 1, "global floor retained")
		context.equal(queue.add_input_with_reclaim_floor(capacity + 2, PackedByteArray([9]), 1).code, Queue.Code.CAPACITY, "newer tail protected")
		context.equal(queue.first_incorrect_frame(), 2, "rejection preserves mismatch")
		queue.reset_prediction()
		context.equal(queue.input(capacity + 2).status, Queue.Status.PREDICTED, "fresh episode")
		context.equal(queue.input(1).status, Queue.Status.CONFIRMED, "side slot bypasses active prediction")
		queue.discard_confirmed_frames(100)
		context.equal(queue.retained_confirmed_input(1).code, Queue.Code.OK, "discard clamps to floor request")
		queue.reset_prediction()
		queue.discard_confirmed_frames(100)
		context.equal(queue.retained_confirmed_input(1).code, Queue.Code.BEFORE_RETAINED, "discard drops side slot")
		context.equal(queue.confirmed_input(capacity).code, Queue.Code.OK, "physical stale ring tag")
		context.equal(queue.retained_confirmed_input(capacity).code, Queue.Code.BEFORE_RETAINED, "stale tag is not recoverable")
		for frame: int in range(capacity + 2, capacity * 4):
			context.equal(queue.add_input_with_reclaim_floor(frame, PackedByteArray([frame]), frame - capacity).code, Queue.Code.OK, "repeated nonpower wrap")
			context.bytes_equal(queue.retained_confirmed_input(frame).bytes, PackedByteArray([frame]), frame, "wrapped actual")
		queue.configure(capacity, PackedByteArray([0]))
		context.equal(queue.confirmed_input(1).code, Queue.Code.NO_CONFIRMED_INPUT, "configure clears side slot")


# Value: protects=atomic reclaim delay and floor validation; fails_when=partial gap evicts before failure; why_new=reclaim setters; seam=none
func _reclaim_delay(context: RefCounted) -> void:
	var queue: RefCounted = Queue.new()
	queue.configure(3, PackedByteArray([0]))
	for frame: int in range(3):
		queue.add_input(frame, PackedByteArray([5 + frame]))
	queue.input(4)
	context.equal(queue.set_frame_delay_with_reclaim_floor(2, 0), Queue.Code.CAPACITY, "failed gap is atomic")
	context.equal(queue.frame_delay(), 0, "failed gap preserves delay")
	context.equal(queue.first_incorrect_frame(), -1, "failed gap preserves prediction")
	context.equal(queue.input(0).status, Queue.Status.PREDICTED, "failed gap did not create side slot")
	context.equal(queue.retained_confirmed_input(0).code, Queue.Code.OK, "failed gap retains ring")
	context.equal(queue.set_frame_delay_with_reclaim_floor(2, 1), Queue.Code.OK, "safe gap reclaims")
	context.equal(queue.input(1).status, Queue.Status.CONFIRMED, "floor is actual during episode")
	context.equal(queue.frame_delay(), 2, "successful gap sets delay")
	for frame: int in range(3, 5):
		context.bytes_equal(queue.retained_confirmed_input(frame).bytes, PackedByteArray([7]), frame, "delay gap keeps the most recent accepted bytes")
	context.equal(queue.add_input_with_reclaim_floor(3, PackedByteArray([7]), 1).code, Queue.Code.CAPACITY, "protected tail after delay")
	context.equal(queue.add_input_with_reclaim_floor(3, PackedByteArray([7]), 2).frame, 5, "retry newer global floor")
	context.equal(queue.retained_confirmed_input(1).code, Queue.Code.BEFORE_RETAINED, "replaced old floor")
	for floor_frame: int in [-1, -2, 2147483648, 9223372036854775807]:
		context.equal(queue.add_input_with_reclaim_floor(4, PackedByteArray([7]), floor_frame).code, Queue.Code.FRAME_RANGE, "invalid add floor")
		context.equal(queue.set_frame_delay_with_reclaim_floor(2, floor_frame), Queue.Code.FRAME_RANGE, "invalid unchanged delay floor")
	context.bytes_equal(queue.retained_confirmed_input(2).bytes, PackedByteArray([7]), 2, "invalid floor preserves side")
	context.equal(queue.add_input_with_reclaim_floor(6, PackedByteArray([7]), 5).code, Queue.Code.OUT_OF_ORDER, "skip cannot reclaim")
	context.equal(queue.add_input_with_reclaim_floor(4, PackedByteArray(), 5).code, Queue.Code.INPUT_WIDTH, "bad width cannot reclaim")
	context.equal(queue.set_frame_delay_with_reclaim_floor(1, 5), Queue.Code.DELAY_DECREASE_UNSUPPORTED, "decrease cannot reclaim")
	var owned: RefCounted = queue.retained_confirmed_input(2)
	owned.bytes[0] = 99
	context.bytes_equal(queue.confirmed_input(2).bytes, PackedByteArray([7]), 2, "returned side owns bytes")
	context.equal(queue.add_input_with_reclaim_floor(4, PackedByteArray([8]), 5).code, Queue.Code.OK, "advance floor beyond oldest")
	context.equal(queue.confirmed_input(2).code, Queue.Code.OK, "noncontiguous side is physically present")
	context.equal(queue.retained_confirmed_input(2).code, Queue.Code.BEFORE_RETAINED, "noncontiguous side is not recovery")
	context.equal(queue.retained_frame_range(), PackedInt64Array([4, 6]), "range excludes the noncontiguous side slot")
	queue.reset_prediction()
	context.equal(queue.input(2).status, Queue.Status.CONFIRMED, "raw Rust input can inspect noncontiguous side")
	var wide: PackedByteArray = PackedByteArray()
	wide.resize(Queue.MAX_INPUT_BYTES)
	context.equal(queue.configure(256, wide), Queue.Code.INVALID_CONFIGURATION, "budget includes side slot")
	context.equal(queue.retained_confirmed_input(4).code, Queue.Code.OK, "invalid budget preserves queue")
	queue.configure(3, PackedByteArray([0]))
	context.equal(queue.add_input_with_reclaim_floor(Queue.FRAME_MAX, PackedByteArray([7]), Queue.FRAME_MAX).code, Queue.Code.CAPACITY, "reclaim startup stays bounded")
	context.equal(queue.confirmed_input(0).code, Queue.Code.NO_CONFIRMED_INPUT, "failed startup preserves empty queue")
	context.equal(queue.add_input_with_reclaim_floor(0, PackedByteArray([7]), 0).frame, 0, "retry atomic startup")
