class_name FortressDriver
extends RefCounted

## Completed step or recovery, after ordered callbacks and event collection. Reentrant driver calls remain BUSY.
signal step_completed(code: int, frame_before: int, frame_after: int)

const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Writer = preload("res://addons/fortress_rollback/core/snapshot_writer.gd")
const Reader = preload("res://addons/fortress_rollback/core/snapshot_reader.gd")
const Native = preload("res://addons/fortress_rollback/core/native_driver.gd")


class LocalInput:
	extends RefCounted
	var player: int
	var sample_frame: int
	var bytes: PackedByteArray


	func _init(slot: int, frame: int, sample: PackedByteArray) -> void:
		player = slot
		sample_frame = frame
		bytes = sample.duplicate()


class SaveResult:
	extends RefCounted
	var ok: bool
	var checksum: PackedByteArray


	func _init(callback_ok: bool = true, saved_checksum: PackedByteArray = PackedByteArray()) -> void:
		ok = callback_ok
		checksum = saved_checksum.duplicate()


class StepResult:
	extends RefCounted
	var code: int
	var frame_before: int
	var frame_after: int
	## Terminal cause of the session; OK while the session runs.
	var reason: int = Types.Code.OK
	## Frame the session failed at; -1 while the session runs.
	var failure_frame: int = -1
	## Ordered request that failed or could not start (Types.Kind), or -1 when unavailable.
	var failure_kind: int = -1
	var events: Array[RefCounted] = []


	func _init(result_code: int, before: int, after: int) -> void:
		code = result_code
		frame_before = before
		frame_after = after


var _session: Session
var _native_backend: Native
var _game: RefCounted
var _is_stepping: bool = false
# Config validates at most eight player slots; indices borrow only this step's input list.
var _sample_indices: PackedInt64Array = PackedInt64Array([-1, -1, -1, -1, -1, -1, -1, -1])
var _local_samples: Array[LocalInput] = []
var _local_supplied: Array[LocalInput] = []


func _init(session: Session = null, game: RefCounted = null) -> void:
	if session != null or game != null:
		configure(session, game)


## Game supplies save_state -> SaveResult and load_state/simulate_frame -> bool.
func configure(session: Session, game: RefCounted) -> int:
	if _is_stepping or (_session != null and _session._mutation_code() == Types.Code.BUSY) or (session != null and session._mutation_code() == Types.Code.BUSY):
		return Types.Code.BUSY
	if session == null or game == null:
		return Types.Code.INVALID_CONFIGURATION
	if not _valid_game(game):
		return Types.Code.INVALID_CONFIGURATION
	_session = session
	_native_backend = null
	_game = game
	return Types.Code.OK


## Select the optional native backend. Endpoint zero marks a local slot.
## Supply four bytes per local slot through step_local(). The caller authenticates and routes native datagrams.
func configure_native(endpoints: PackedInt32Array, game: RefCounted, snapshot_limit: int) -> int:
	return _configure_native(endpoints, game, snapshot_limit, false)


## Run an upstream local sync test with 2–8 local slots, four-byte rows and check distance two.
func configure_native_sync_test(players: int, game: RefCounted, snapshot_limit: int) -> int:
	var endpoints: PackedInt32Array = PackedInt32Array()
	if players >= 2 and players <= 8:
		endpoints.resize(players)
	return _configure_native(endpoints, game, snapshot_limit, true)


func _configure_native(endpoints: PackedInt32Array, game: RefCounted, snapshot_limit: int, sync_test: bool) -> int:
	if _is_stepping or (_session != null and _session._mutation_code() == Types.Code.BUSY):
		return Types.Code.BUSY
	if not _valid_game(game):
		return Types.Code.INVALID_CONFIGURATION
	var backend: Native = Native.new()
	var code: int = backend.configure(endpoints, game, snapshot_limit, _native_save_succeeded, sync_test)
	if code == Types.Code.OK:
		_session = null
		_game = null
		_native_backend = backend
	return code


func uses_native_backend() -> bool:
	return _native_backend != null


func receive_native(endpoint: int, bytes: PackedByteArray) -> bool:
	return receive_native_result(endpoint, bytes) == Native.ReceiveCode.ACCEPTED


## A full queue leaves the valid datagram with the caller for retry after step_local().
func receive_native_result(endpoint: int, bytes: PackedByteArray) -> int:
	if _native_backend == null or _is_stepping:
		return Native.ReceiveCode.REJECTED
	return _native_backend.receive_result(endpoint, bytes)


func drain_native_packets() -> Array[Dictionary]:
	if _native_backend == null or _is_stepping:
		return []
	return _native_backend.drain_packets()


func native_interrupted_endpoints() -> PackedInt32Array:
	return _native_backend.interrupted_endpoints() if _native_backend != null else PackedInt32Array()


func native_terminal_detail() -> String:
	return _native_backend.terminal_detail() if _native_backend != null else ""


## One-based native endpoint for a disconnect, or zero when unavailable.
func native_terminal_endpoint() -> int:
	return _native_backend.terminal_endpoint() if _native_backend != null else 0


static func _valid_game(game: RefCounted) -> bool:
	for method: String in ["save_state", "load_state", "simulate_frame"]:
		if not accepts_callback_arguments(game, method):
			return false
	return true


static func _native_save_succeeded(saved: Variant) -> bool:
	return saved is SaveResult and saved.ok


## Whether a game method accepts the frame and view arguments supplied by the driver.
## Rejects incompatible reflected types. Erased script annotations and implementation remain the game's responsibility.
static func accepts_callback_arguments(game: RefCounted, name: String) -> bool:
	if game == null:
		return false
	for method: Dictionary in game.get_method_list():
		if method.name != name:
			continue
		var argument_count: int = method.args.size()
		var required_count: int = argument_count - method.default_args.size()
		var is_vararg: bool = (method.flags & METHOD_FLAG_VARARG) != 0
		if required_count > 2 or (argument_count < 2 and not is_vararg):
			return false
		if argument_count > 0 and method.args[0].type not in [TYPE_NIL, TYPE_INT, TYPE_FLOAT]:
			return false
		if argument_count > 1:
			var view_argument: Dictionary = method.args[1]
			if view_argument.type not in [TYPE_NIL, TYPE_OBJECT]:
				return false
			if view_argument.type == TYPE_OBJECT and not _accepts_view_class(view_argument.class_name, name):
				return false
		return true
	return false


static func _accepts_view_class(view_class: StringName, method: String) -> bool:
	if view_class == &"":
		return true
	if ClassDB.class_exists(view_class):
		return ClassDB.is_parent_class("RefCounted", view_class)
	var script: Script = Writer if method == "save_state" else (Reader if method == "load_state" else Types.FrameInputs)
	while script != null:
		if script.get_global_name() == view_class:
			return true
		script = script.get_base_script()
	return false


## Consume the session's ordered requests; simulation and recovery policy stay in session.
## Rejected sample metadata, conflicts and incomplete lists leave the accepted poll time unchanged.
func step(now_us: int, local_inputs: Array[LocalInput]) -> StepResult:
	if _native_backend != null:
		return _native_unsupported()
	if _session != null:
		_session._touch_exposed_confirmed()
	var before: int = _session._current if _session != null else 0
	return _step(now_us, local_inputs, true, before)


## Supply fixed-width bytes in ascending local-player order; frame metadata is inferred.
## Empty bytes omit a retained stalled sample. Reuses bounded wrappers; submitted bytes remain owned by the session.
func step_local(now_us: int, local_inputs: Array[PackedByteArray]) -> StepResult:
	if _native_backend != null:
		var before_native: int = _native_backend.status().current_frame
		if _is_stepping:
			return _result(Types.Code.BUSY, before_native)
		_is_stepping = true
		return _finish(_native_backend._step(now_us, local_inputs), before_native)
	if _session != null:
		_session._touch_exposed_confirmed()
	var before: int = _session._current if _session != null else 0
	if _is_stepping:
		return _result(Types.Code.BUSY, before)
	if _session == null or _game == null:
		return _result(Types.Code.NOT_CONFIGURED, before)
	var code: int = _session._poll_code(now_us)
	if code != Types.Code.OK:
		_is_stepping = true
		return _finish(code, before)
	code = _session._check_advance_limits()
	if code != Types.Code.OK:
		_is_stepping = true
		return _finish(code, before)
	var local_mask: int = _session._local_mask
	var local_count: int = 0
	for player: int in range(_sample_indices.size()):
		if (local_mask & (1 << player)) != 0:
			local_count += 1
	if local_inputs.size() != local_count:
		_is_stepping = true
		return _finish(Types.Code.INVALID_CONFIGURATION, before)
	while _local_samples.size() < local_count:
		_local_samples.append(LocalInput.new(0, 0, PackedByteArray()))
	var index: int = 0
	for player: int in range(_sample_indices.size()):
		if (local_mask & (1 << player)) == 0:
			continue
		var sample: LocalInput = _local_samples[index]
		sample.player = player
		sample.sample_frame = before
		sample.bytes = local_inputs[index]
		index += 1
	# Empty rows use the same omitted-slot and retained-input checks as step().
	_local_supplied.clear()
	for slot: int in range(local_count):
		var sample: LocalInput = _local_samples[slot]
		if not sample.bytes.is_empty():
			_local_supplied.append(sample)
	var result: StepResult = _step(now_us, _local_supplied, true, before)
	_local_supplied.clear()
	for sample: LocalInput in _local_samples:
		sample.bytes = PackedByteArray()
	return result


## Apply pending corrections and finalize confirmed recording history without advancing a new frame.
## Preserves staged samples and emits step_completed after ordered recovery callbacks.
func recover(now_us: int) -> StepResult:
	if _native_backend != null:
		return _native_unsupported()
	if _session != null:
		_session._touch_exposed_confirmed()
	var empty: Array[LocalInput] = []
	var before: int = _session._current if _session != null else 0
	return _step(now_us, empty, false, before)


## Save the finalized replay boundary without a new sample or simulation frame. Read replay() after OK.
## Uses ordinary ordered callbacks, failure diagnostics, view expiry and completion notification guards.
func capture_replay_boundary() -> StepResult:
	if _native_backend != null:
		return _native_unsupported()
	if _session != null:
		_session._touch_exposed_confirmed()
	var before: int = _session._current if _session != null else 0
	if _is_stepping:
		return _result(Types.Code.BUSY, before)
	if _session == null or _game == null:
		return _result(Types.Code.NOT_CONFIGURED, before)
	_is_stepping = true
	return _consume_requests(_session.begin_capture_replay_boundary(), before)


## Owned session status: current and confirmed frames, lifecycle, terminal reason and failure frame.
## A client that only holds the driver still learns why a session stopped.
func status() -> Types.Status:
	if _native_backend != null:
		return _native_backend.status()
	return _session.status() if _session != null else Types.Status.new()


## Owned session counters: rollbacks, resimulated and advanced frames, and prediction stalls.
func statistics() -> Types.Statistics:
	if _native_backend != null:
		return _native_backend.statistics()
	return _session.statistics() if _session != null else Types.Statistics.new()


## Owned opt-in canonical evidence, including after failure. Empty before configuration or while capture is disabled.
## Payloads remain local; callers decide whether to save or share them.
func diagnostic_trace() -> Dictionary:
	return _session.diagnostic_trace() if _session != null else { }


## Owned local sample retained through a stalled step; MISSING_LOCAL_INPUT when a new sample is needed.
## The result frame includes the local input delay, matching the expert session's scheduled frame.
func scheduled_local_input(player: int) -> Types.InputResult:
	if _native_backend != null:
		return _native_backend.scheduled_local_input(player)
	if _session == null:
		var result: Types.InputResult = Types.InputResult.new()
		result.code = Types.Code.NOT_CONFIGURED
		return result
	return _session.scheduled_local_input(player)


## Owned fixed-width neutral sample for constructing local input rows without retaining configuration.
## Empty before the session is configured; safe during callbacks and after termination.
func neutral_input() -> PackedByteArray:
	if _native_backend != null:
		return PackedByteArray([0, 0, 0, 0])
	return _session.neutral_input() if _session != null else PackedByteArray()


## Local delay now in effect, or -1 before configuration or for a nonlocal slot.
func input_delay(player: int) -> int:
	if _native_backend != null:
		return 0 if player in _native_backend.local_players() else -1
	return _session.input_delay(player) if _session != null else -1


## Owned local-player slots in the ascending order accepted by step_local().
## Empty before configuration or for receive-only playback; safe during callbacks.
func local_players() -> PackedInt32Array:
	if _native_backend != null:
		return _native_backend.local_players()
	var players: PackedInt32Array = PackedInt32Array()
	if _session != null:
		for player: int in range(_sample_indices.size()):
			if _session.input_delay(player) >= 0:
				players.append(player)
	return players


## Change local delay between driver calls, including while stalled. See the session's delay limits.
## Call the peer session's setter instead when it owns network publication.
func set_input_delay(player: int, delay: int) -> Types.Result:
	if _is_stepping:
		return Types.Result.new(Types.Code.BUSY)
	if _native_backend != null:
		return Types.Result.new(Types.Code.UNSUPPORTED)
	return _session.set_input_delay(player, delay) if _session != null else Types.Result.new(Types.Code.NOT_CONFIGURED)


## Owned finalized inputs for a simulated confirmed frame; null while unavailable or under correction.
## Rows stay live across later driver calls, unlike callback input views. Read before queue history wraps.
func confirmed_inputs(frame: int) -> Types.FrameInputs:
	return _session.confirmed_inputs(frame) if _session != null else null


## Owned confirmed recording prefix; null before configuration or when replay recording is disabled.
## Pending corrections hide the provisional tail until ordered recovery callbacks complete.
func replay() -> RefCounted:
	return _session.replay() if _session != null else null


## Owned recording capacity and finalized/pending/omitted frame counts, without copying the replay.
func recording_status() -> Types.RecordingStatus:
	return _session.recording_status() if _session != null else Types.RecordingStatus.new()


## Stop the owned session and expire active views, including during callbacks or completion handlers.
## Keeps the session's first terminal cause. Before configuration this is a no-op.
func terminate(reason: int = Types.Code.TERMINATED) -> void:
	if _native_backend != null:
		_native_backend.terminate(reason)
	if _session != null:
		_session.terminate(reason)


func _native_unsupported() -> StepResult:
	var current: Types.Status = _native_backend.status()
	return _result(Types.Code.BUSY if _is_stepping else Types.Code.UNSUPPORTED, current.current_frame, current)


func _step(now_us: int, local_inputs: Array[LocalInput], allow_advance: bool, before: int) -> StepResult:
	if _is_stepping:
		return _result(Types.Code.BUSY, before)
	if _session == null or _game == null:
		return _result(Types.Code.NOT_CONFIGURED, before)
	_is_stepping = true
	var code: int = _session._poll_code(now_us)
	if code != Types.Code.OK:
		return _finish(code, before)
	if allow_advance:
		code = _session._check_advance_limits()
		if code != Types.Code.OK:
			return _finish(code, before)
		# Reject malformed lists before any valid prefix becomes a retained stalled sample.
		_sample_indices.fill(-1)
		for index: int in range(local_inputs.size()):
			var sample: LocalInput = local_inputs[index]
			if sample == null:
				return _finish(Types.Code.INVALID_CONFIGURATION, before)
			code = _session.validate_local_input(sample.player, sample.sample_frame, sample.bytes)
			if code != Types.Code.OK:
				return _finish(code, before)
			var prior_index: int = _sample_indices[sample.player]
			if prior_index != -1 and local_inputs[prior_index].bytes != sample.bytes:
				return _finish(Types.Code.INPUT_ALREADY_SUBMITTED, before)
			_sample_indices[sample.player] = index
		var local_mask: int = _session._local_mask
		for player: int in range(_sample_indices.size()):
			if _sample_indices[player] != -1 or (local_mask & (1 << player)) == 0:
				continue
			if _session._scheduled_local_input_code(player) == Types.Code.MISSING_LOCAL_INPUT:
				# No batch can open without this sample. Let the engine prioritize terminal exhaustion.
				return _finish(_session.begin_advance().code, before)
	else:
		code = _session._recovery_code()
		if code != Types.Code.OK:
			return _finish(code, before)
	var built_in_session: bool = _session.get_script() == Session
	code = _session._poll_time_code(now_us) if built_in_session else _session.poll(now_us).code
	if code != Types.Code.OK:
		return _finish(code, before)
	if allow_advance:
		for index: int in _sample_indices:
			if index == -1:
				continue
			var sample: LocalInput = local_inputs[index]
			code = _session._submit_local_input_code(sample.player, sample.sample_frame, sample.bytes) if built_in_session \
					else _session.submit_local_input(sample.player, sample.sample_frame, sample.bytes).code
			if code != Types.Code.OK:
				return _finish(code, before)
	var advance: Types.Result = _session.begin_advance() if allow_advance else _session.begin_recovery()
	return _consume_requests(advance, before)


func _consume_prepared_requests(opened: Types.Result, before: int) -> StepResult:
	_is_stepping = true
	return _consume_requests(opened, before)


func _consume_requests(advance: Types.Result, before: int) -> StepResult:
	var code: int = advance.code
	if advance.code != Types.Code.READY:
		return _finish(advance.code, before)
	var built_in_session: bool = _session.get_script() == Session
	while true:
		var request: Types.Request = advance.batch.next_request()
		if request == null:
			if _session._reason != Types.Code.OK:
				code = _session._reason
			return _finish(code, before)
		# Capture identities before application callbacks can edit request metadata.
		var batch_id: int = request.batch_id
		var request_id: int = request.request_id
		var ok: bool = false
		var checksum: PackedByteArray = PackedByteArray()
		code = _session._begin_driver_callback()
		if code != Types.Code.OK:
			return _finish(code, before)
		match request.kind:
			Types.Kind.SAVE:
				# Callback results cross the dynamic application boundary before validation.
				var saved: Variant = _game.save_state(request.frame, request.writer)
				if saved is SaveResult:
					ok = saved.ok
					checksum = saved.checksum
			Types.Kind.LOAD:
				var loaded: Variant = _game.load_state(request.frame, request.reader)
				ok = loaded is bool and loaded
			Types.Kind.ADVANCE:
				var simulated: Variant = _game.simulate_frame(request.frame, request.inputs)
				ok = simulated is bool and simulated
		_session._end_driver_callback()
		if built_in_session:
			code = _session._complete_request_code(batch_id, request_id, ok, checksum)
		else:
			code = _session.complete_request(batch_id, request_id, ok, checksum).code
		if code != Types.Code.OK:
			return _finish(code, before)
	return _finish(code, before)


func _result(code: int, before: int, completed_status: Types.Status = null) -> StepResult:
	if _native_backend == null:
		var session_result: StepResult = StepResult.new(code, before, _session._current if _session != null else 0)
		if _session != null:
			_session._touch_exposed_confirmed()
			# A stopped session keeps its own cause, so a client can tell a desync from a plain stop.
			session_result.reason = _session._reason
			session_result.failure_frame = _session._failure_frame
			session_result.failure_kind = _session._failure_kind
		return session_result
	var status: Types.Status = completed_status
	if status == null:
		status = self.status()
	var result: StepResult = StepResult.new(code, before, status.current_frame)
	result.reason = status.reason
	result.failure_frame = status.failure_frame
	result.failure_kind = status.failure_kind
	return result


func _finish(code: int, before: int, completed_status: Types.Status = null) -> StepResult:
	var result: StepResult = _result(code, before, completed_status)
	# An externally opened expert batch owns its events until completion.
	if code != Types.Code.BUSY and code != Types.Code.NOT_CONFIGURED:
		if _session != null:
			result.events = _session.drain_events()
			_session._begin_driver_notification()
		step_completed.emit(result.code, result.frame_before, result.frame_after)
		if _session != null:
			_session._end_driver_notification()
		# A handler may cancel future work after this operation already completed.
		if _native_backend == null:
			if _session != null:
				# Match status()'s side effects after end-of-step handlers can advance confirmation.
				_session._touch_exposed_confirmed()
				result.reason = _session._reason
				result.failure_frame = _session._failure_frame
				result.failure_kind = _session._failure_kind
		else:
			var status: Types.Status = self.status()
			result.reason = status.reason
			result.failure_frame = status.failure_frame
			result.failure_kind = status.failure_kind
	_is_stepping = false
	return result
