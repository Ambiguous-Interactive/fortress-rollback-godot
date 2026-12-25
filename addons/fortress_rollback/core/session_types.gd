class_name FortressSessionTypes
extends RefCounted

const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")

enum Code {
	OK,
	READY,
	MISSING_LOCAL_INPUT,
	PREDICTION_STALL,
	BUSY,
	NOT_CONFIGURED,
	INVALID_CONFIGURATION,
	INVALID_PLAYER,
	INVALID_FRAME,
	INPUT_WIDTH,
	INPUT_ALREADY_SUBMITTED,
	INVALID_TIME,
	STALE_REQUEST,
	HISTORY_UNAVAILABLE,
	CALLBACK_FAILED,
	SNAPSHOT_FAILED,
	FRAME_EXHAUSTED,
	INPUT_FAILED,
	DESYNC,
	TERMINATED,
	EXPIRED_VIEW,
	NOT_SYNCHRONIZED,
	NETWORK_BACKPRESSURE,
	PROTOCOL_FAILED,
	UNSUPPORTED,
	INCOMPATIBLE_RECORDING,
}
enum Kind {
	SAVE,
	LOAD,
	ADVANCE,
}
enum Lifecycle {
	RUNNING,
	TERMINATED,
}


## Plain-language cause for a session status or failure code, for user-facing
## labels and reports. Unknown reasons keep their number so diagnostics stay
## identifiable; every documented code gets short lowercase text.
static func reason_text(reason: int) -> String:
	match reason:
		Code.OK:
			return "no failure"
		Code.READY:
			return "ready to advance"
		Code.MISSING_LOCAL_INPUT:
			return "local input missing"
		Code.PREDICTION_STALL:
			return "waiting for confirmed remote input"
		Code.BUSY:
			return "active game work"
		Code.NOT_CONFIGURED:
			return "not configured"
		Code.INVALID_CONFIGURATION:
			return "invalid configuration"
		Code.INVALID_PLAYER:
			return "invalid player"
		Code.INVALID_FRAME:
			return "invalid frame"
		Code.INPUT_WIDTH:
			return "input width mismatch"
		Code.INPUT_ALREADY_SUBMITTED:
			return "input already submitted"
		Code.INVALID_TIME:
			return "invalid protocol time"
		Code.STALE_REQUEST:
			return "request expired"
		Code.HISTORY_UNAVAILABLE:
			return "required history is no longer retained"
		Code.CALLBACK_FAILED:
			return "game callback failed"
		Code.SNAPSHOT_FAILED:
			return "snapshot failed"
		Code.FRAME_EXHAUSTED:
			return "frame limit reached"
		Code.INPUT_FAILED:
			return "confirmed input failed"
		Code.DESYNC:
			return "state checksum mismatch"
		Code.TERMINATED:
			return "terminated"
		Code.EXPIRED_VIEW:
			return "request view expired"
		Code.NOT_SYNCHRONIZED:
			return "waiting for synchronization"
		Code.NETWORK_BACKPRESSURE:
			return "network backpressure"
		Code.PROTOCOL_FAILED:
			return "protocol failure"
		Code.UNSUPPORTED:
			return "unsupported"
		Code.INCOMPATIBLE_RECORDING:
			return "recording does not match this game"
		_:
			return "reason code %d" % reason


class Result:
	extends RefCounted
	var code: int
	var batch: RefCounted
	var value: int = 0


	func _init(result_code: int, result_batch: RefCounted = null) -> void:
		code = result_code
		batch = result_batch


class Status:
	extends RefCounted
	var current_frame: int = 0
	var confirmed_frame: int = -1
	var lifecycle: int = Lifecycle.RUNNING
	var reason: int = Code.OK
	var failure_frame: int = -1
	var failure_kind: int = -1
	var pending_rollback_frame: int = -1


## Owned recording progress. Zero capacity means recording is disabled or not configured.
## Pending frames are simulated inputs inside the cap that are not yet safe to export.
## Omitted frames are simulated inputs beyond the cap; gameplay continues without recording them.
class RecordingStatus:
	extends RefCounted
	var capacity_frames: int = 0
	var finalized_frames: int = 0
	var pending_frames: int = 0
	var omitted_frames: int = 0


class Statistics:
	extends RefCounted
	var rollback_count: int = 0
	var resimulated_frames: int = 0
	var advanced_frames: int = 0
	var prediction_stalls: int = 0
	var last_rollback_depth: int = 0
	var max_rollback_depth: int = 0


class InputResult:
	extends RefCounted
	var frame: int = -1
	var code: int = Code.OK
	var bytes: PackedByteArray = PackedByteArray()
	var status: int = 0


class FrameInputs:
	extends RefCounted
	var _bytes: Array[PackedByteArray] = []
	var _statuses: PackedInt32Array = PackedInt32Array()
	var _statuses_valid: bool = true
	var _live: bool = true


	func _init(input_bytes: Array[PackedByteArray] = [], input_statuses: PackedInt32Array = PackedInt32Array()) -> void:
		for bytes: PackedByteArray in input_bytes:
			_bytes.append(bytes.duplicate())
		_statuses = input_statuses.duplicate()
		_statuses_valid = _statuses_valid_row()


	## Internal construction from fresh immutable input snapshots; public callers keep owned copies.
	static func _from_owned(input_bytes: Array[PackedByteArray], input_statuses: PackedInt32Array) -> FrameInputs:
		var view: FrameInputs = FrameInputs.new()
		view._bytes = input_bytes
		view._statuses = input_statuses
		view._statuses_valid = view._statuses_valid_row()
		return view


	func _statuses_valid_row() -> bool:
		if _statuses.size() != _bytes.size():
			return false
		for status: int in _statuses:
			if status < Queue.Status.NONE or status > Queue.Status.DISCONNECTED:
				return false
		return true


	func read(player: int) -> InputResult:
		var result: InputResult = InputResult.new()
		result.code = _read_code(player)
		if result.code == Code.OK:
			result.bytes = _bytes[player].duplicate()
			result.status = _statuses[player]
		return result


	## Live slot count; -1 means the callback view has expired.
	func player_count() -> int:
		return _bytes.size() if _live else -1


	## Applied input status without copying sample bytes or allocating a result wrapper.
	## Returns -1 for an expired view, invalid player or invalid status row.
	func input_status(player: int) -> int:
		return _statuses[player] if _read_code(player) == Code.OK else -1


	## Copy one fixed-width sample into caller-owned storage, without allocating a result wrapper.
	## Rejection preserves destination. Use input_status() for the applied status.
	func read_into(player: int, destination: PackedByteArray) -> int:
		var code: int = _read_code(player)
		if code != Code.OK:
			return code
		var sample: PackedByteArray = _bytes[player]
		if destination.size() != sample.size():
			return Code.INPUT_WIDTH
		destination.clear()
		destination.append_array(sample)
		return Code.OK


	func _read_code(player: int) -> int:
		if not _live:
			return Code.EXPIRED_VIEW
		if player < 0 or player >= _bytes.size():
			return Code.INVALID_PLAYER
		if not _statuses_valid:
			return Code.INVALID_CONFIGURATION
		return Code.OK


	func size() -> Result:
		var result: Result = Result.new(Code.OK if _live else Code.EXPIRED_VIEW)
		result.value = _bytes.size() if _live else 0
		return result


	func _expire() -> void:
		_live = false
		_bytes.clear()
		_statuses.clear()


class Request:
	extends RefCounted
	var kind: int
	var frame: int
	var batch_id: int
	var request_id: int
	var writer: RefCounted
	var reader: RefCounted
	var inputs: FrameInputs


class Batch:
	extends RefCounted
	var _session: WeakRef
	var _id: int


	func _init(session: RefCounted, identity: int) -> void:
		_session = weakref(session)
		_id = identity


	func next_request() -> Request:
		var session: RefCounted = _session.get_ref()
		return session._next_request(_id) if session != null else null
