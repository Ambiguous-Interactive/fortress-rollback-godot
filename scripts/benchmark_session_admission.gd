extends SceneTree

# Stop at the first missed precondition so an idle or incomplete workload has no timing result.
# gdlint: disable=max-returns
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const State = preload("res://addons/fortress_rollback/core/snapshot_status.gd")
const REPLAY_FRAMES: int = 16000
const SNAPSHOT_BYTES: int = 1048576

var capture_us: Array[int] = []
var correction_us: Array[int] = []
var rejected_us: Array[int] = []
var replay_exports: Array[Dictionary] = []
var digest: String
var check: PackedByteArray = PackedByteArray()


func _initialize() -> void:
	check.resize(16)
	check.fill(17)
	if not _measure_capture() or not _measure_correction():
		push_error("Workload did not execute as specified")
		quit(1)
		return
	print(JSON.stringify({
		"capture_us": capture_us, "rejected_us": rejected_us, "correction_us": correction_us, "replay_digest": digest, "replay_exports": replay_exports,
	}))
	quit(0)


func _measure_capture() -> bool:
	var config: Config = Config.new()
	config.max_prediction_frames = 0
	config.check_distance = 0
	config.history_slots = 1
	config.queue_capacity = 8
	config.max_snapshot_bytes = 32
	config.sync_test = false
	config.input_width = 512
	config.neutral_input.resize(512)
	config.local_players = PackedInt32Array([0, 1])
	config.replay_max_frames = REPLAY_FRAMES
	config.storage_budget_bytes = config.required_storage_bytes()
	var session: Session = Session.new()
	if session.configure(config) != Types.Code.OK or session.set_confirmation_limit(-1).code != Types.Code.OK:
		return false
	var sample: PackedByteArray = config.neutral_input.duplicate()
	for frame: int in REPLAY_FRAMES:
		sample.encode_s32(0, frame)
		for player: int in 2:
			if session.submit_local_input(player, frame, sample).code != Types.Code.OK:
				return false
		var batch: Types.Result = session.begin_advance()
		if batch.code != Types.Code.READY:
			return false
		var request: Types.Request = batch.batch.next_request()
		if request.kind != Types.Kind.ADVANCE or session.complete_request(request.batch_id, request.request_id, true).code != Types.Code.OK:
			return false
	for attempt: int in 12:
		var start: int = Time.get_ticks_usec()
		var refused: Types.Result = session.begin_capture_replay_boundary()
		rejected_us.append(Time.get_ticks_usec() - start)
		if refused.code != Types.Code.PREDICTION_STALL:
			return false
	if not _measure_exports(session):
		return false
	for attempt: int in 12:
		var start: int = Time.get_ticks_usec()
		var batch: Types.Result = session.begin_capture_replay_boundary()
		capture_us.append(Time.get_ticks_usec() - start)
		if batch.code != Types.Code.READY:
			return false
		var request: Types.Request = batch.batch.next_request()
		if request.kind != Types.Kind.SAVE or request.frame != REPLAY_FRAMES or request.writer.write_bytes(check) != State.Code.OK:
			return false
		if session.complete_request(request.batch_id, request.request_id, true, check).code != Types.Code.OK or batch.batch.next_request() != null:
			return false
	var replay: RefCounted = session.replay()
	if replay.frame_count() != REPLAY_FRAMES or replay.checksum(REPLAY_FRAMES) != check:
		return false
	var sha: HashingContext = HashingContext.new()
	sha.start(HashingContext.HASH_SHA256)
	sha.update(replay.to_bytes())
	digest = sha.finish().hex_encode()
	return true


func _measure_exports(session: Session) -> bool:
	const REPETITIONS: int = 200
	for frames: int in [0, 1, REPLAY_FRAMES / 2, REPLAY_FRAMES]:
		if session.set_confirmation_limit(frames - 1).code != Types.Code.OK or session.recording_status().finalized_frames != frames:
			return false
		var samples: Array[int] = []
		for trial: int in 5:
			var start: int = Time.get_ticks_usec()
			for attempt: int in REPETITIONS:
				session.replay()
			samples.append(Time.get_ticks_usec() - start)
		var replay: RefCounted = session.replay()
		if replay.frame_count() != frames:
			return false
		var bytes: PackedByteArray = replay.to_bytes()
		if bytes.is_empty():
			return false
		var sha: HashingContext = HashingContext.new()
		sha.start(HashingContext.HASH_SHA256)
		sha.update(bytes)
		samples.sort()
		replay_exports.append({"frames": frames, "median_us_for_200": samples[2], "digest": sha.finish().hex_encode()})
	return true


func _measure_correction() -> bool:
	var config: Config = Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.local_players = PackedInt32Array([0])
	config.max_snapshot_bytes = SNAPSHOT_BYTES
	config.storage_budget_bytes = config.required_storage_bytes()
	var session: Session = Session.new()
	var snapshot: PackedByteArray = PackedByteArray()
	snapshot.resize(SNAPSHOT_BYTES)
	snapshot.fill(123)
	for attempt: int in 48:
		if session.configure(config) != Types.Code.OK or session.submit_local_input(0, 0, PackedByteArray([1])).code != Types.Code.OK:
			return false
		var stepped: Types.Result = session.begin_advance()
		if stepped.code != Types.Code.READY:
			return false
		var save: Types.Request = stepped.batch.next_request()
		if save.kind != Types.Kind.SAVE or save.writer.write_bytes(snapshot) != State.Code.OK:
			return false
		if session.complete_request(save.batch_id, save.request_id, true, check).code != Types.Code.OK:
			return false
		var advanced: Types.Request = stepped.batch.next_request()
		if advanced.kind != Types.Kind.ADVANCE or advanced.inputs.read(1).bytes != PackedByteArray([0]):
			return false
		if session.complete_request(advanced.batch_id, advanced.request_id, true).code != Types.Code.OK:
			return false
		if session.receive_input(1, 0, PackedByteArray([7])).code != Types.Code.OK:
			return false
		var start: int = Time.get_ticks_usec()
		var repair: Types.Result = session.begin_recovery()
		correction_us.append(Time.get_ticks_usec() - start)
		if repair.code != Types.Code.READY:
			return false
		var load_request: Types.Request = repair.batch.next_request()
		if load_request.kind != Types.Kind.LOAD or load_request.frame != 0:
			return false
		if load_request.reader.read_bytes(SNAPSHOT_BYTES).bytes != snapshot:
			return false
		if session.complete_request(load_request.batch_id, load_request.request_id, true).code != Types.Code.OK:
			return false
		var corrected: Types.Request = repair.batch.next_request()
		if corrected.kind != Types.Kind.ADVANCE or corrected.inputs.read(1).bytes != PackedByteArray([7]):
			return false
		if session.complete_request(corrected.batch_id, corrected.request_id, true).code != Types.Code.OK:
			return false
		var final: Types.Request = repair.batch.next_request()
		if final.kind != Types.Kind.SAVE or final.frame != 1 or final.writer.write_bytes(snapshot) != State.Code.OK:
			return false
		if session.complete_request(final.batch_id, final.request_id, true, check).code != Types.Code.OK:
			return false
	return true
