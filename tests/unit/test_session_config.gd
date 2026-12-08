extends RefCounted

# Value: protects=session defaults and exact startup boundaries; fails_when=capacity, delay or checksums drift; why_new=compares the pinned Rust settings; seam=none
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Protocol = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Validation = preload("res://addons/fortress_rollback/protocol/protocol_validation.gd")
const Handshake = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const InputEndpoint = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const Lifecycle = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["defaults", "bounds"])


func run_case(name: String, context: RefCounted) -> void:
	var actual: Dictionary = _defaults(context) if name == "defaults" else _bounds(context)
	var expected: Dictionary
	if name == "defaults":
		expected = {
			"players": 2,
			"prediction": 8,
			"check_distance": 2,
			"input_delay": 0,
			"queue": 128,
			"snapshot_slots": 9,
			"dense_snapshots": true,
			"checksum_interval": 60,
			"checksum_history": 128,
		}
	else:
		expected = {
			"queue_minimum": 2,
			"raw_delay_maximum": 1,
			"raw_delay_rejection": "invalid_queue_configuration",
			"session_delay_118": 118,
			"session_delay_119": "invalid_session_configuration",
			"session_delay_120": "invalid_session_configuration",
			"lockstep_prediction": 0,
			"lockstep_history": 1,
			"prediction_128": 128,
			"prediction_129": "invalid_session_configuration",
			"check_distance_below_window": 7,
			"check_distance_at_window": 8,
			"checksum_interval_off": true,
			"checksum_interval_one": true,
			"checksum_interval_zero_as_on": "disabled",
			"checksum_history_zero": "invalid_lifecycle_options",
			"checksum_history_one": true,
			"checksum_history_4097": false,
		}
	for field: String in expected:
		context.equal(actual[field], expected[field], name + " " + field)
	context.state(0, JSON.stringify(actual).to_utf8_buffer())
	context.finish()


func _settings() -> Config:
	var config: Config = Config.new()
	config.max_snapshot_bytes = 1
	config.storage_budget_bytes = 65536
	return config


func _defaults(context: RefCounted) -> Dictionary:
	var config: Config = _settings()
	var session: Session = Session.new()
	context.equal(session.configure(config), Types.Code.OK, "configure default sync-test with explicit storage")
	var saves: Array[int] = []
	var checksum: PackedByteArray = PackedByteArray()
	checksum.resize(16)
	for frame: int in range(2):
		for player: int in range(2):
			context.equal(session.submit_local_input(player, frame, PackedByteArray([42])).code, Types.Code.OK, "submit default sample")
		var result: Types.Result = session.begin_advance()
		context.equal(result.code, Types.Code.READY, "default tick ready")
		if result.code != Types.Code.READY:
			break
		var request: Types.Request = result.batch.next_request()
		while request != null:
			if request.kind == Types.Kind.SAVE:
				saves.append(request.frame)
				request.writer.write_bytes(PackedByteArray([0]))
				context.equal(session.complete_request(request.batch_id, request.request_id, true, checksum).code, Types.Code.OK, "complete save")
			elif request.kind == Types.Kind.ADVANCE:
				context.equal(request.inputs.read(0).bytes, PackedByteArray([42]), "zero delay uses current sample")
				context.equal(session.complete_request(request.batch_id, request.request_id, true).code, Types.Code.OK, "complete advance")
			else:
				context.equal(request.kind, Types.Kind.ADVANCE, "initial ticks only save and advance")
				break
			request = result.batch.next_request()
	var profile: Protocol.Config = Protocol.Config.new()
	var peer: Dictionary = _peer_configure(config.input_delay, profile)
	context.equal(peer.code, InputEndpoint.Code.OK, "start a peer with default checksum cadence")
	return {
		"players": config.player_count,
		"prediction": config.max_prediction_frames,
		"check_distance": config.check_distance,
		"input_delay": session.input_delay(0),
		"queue": config.queue_capacity,
		"snapshot_slots": config.history_slots,
		"dense_snapshots": saves == [0, 1],
		"checksum_interval": peer.next_checksum_frame,
		"checksum_history": Lifecycle.Options.new().max_checksum_frames,
	}


func _bounds(context: RefCounted) -> Dictionary:
	var queue: Queue = Queue.new()
	context.equal(queue.configure(1, PackedByteArray([0])), Queue.Code.INVALID_CONFIGURATION, "one-slot raw queue rejected")
	context.equal(queue.configure(2, PackedByteArray([0])), Queue.Code.OK, "two-slot raw queue accepted")
	context.equal(queue.set_frame_delay(1), Queue.Code.OK, "last raw delay accepted")
	var queue_rejection: int = queue.set_frame_delay(2)
	var added: Queue.Result = queue.add_input(0, PackedByteArray([42]))
	context.equal(added.code, Queue.Code.OK, "valid raw delay survives rejection")
	var config: Config = _settings()
	var session: Session = Session.new()
	var observed: Dictionary = {
		"queue_minimum": 2,
		"raw_delay_maximum": added.frame,
		"raw_delay_rejection": "invalid_queue_configuration" if queue_rejection == Queue.Code.INVALID_CONFIGURATION else queue_rejection,
	}
	for delay: int in [118, 119, 120]:
		config.input_delay = delay
		var code: int = session.configure(config)
		observed["session_delay_" + str(delay)] = session.input_delay(0) if code == Types.Code.OK else _rejection(code)
		context.equal(session.input_delay(0), 118, "rejected configuration preserves last accepted delay")
		context.equal(session.status().current_frame, 0, "constructor never advances")
	context.equal(Peer.max_input_delay(config), 55, "two peers can use the largest supported delay together")
	context.equal(_peer_configure(55, Protocol.Config.new()).code, InputEndpoint.Code.OK, "peer startup permits the last symmetric delay")
	context.equal(_peer_configure(56, Protocol.Config.new()).code, InputEndpoint.Code.INVALID_ARGUMENT, "peer startup rejects delay above the symmetric budget")
	config.input_delay = 0
	for distance: int in [7, 8]:
		config.check_distance = distance
		var boundary: String = "below" if distance == 7 else "at"
		observed["check_distance_" + boundary + "_window"] = _configured(session, config, distance)
	config.sync_test = false
	config.check_distance = 0
	config.max_prediction_frames = 0
	config.history_slots = 1
	observed["lockstep_prediction"] = _configured(session, config, config.max_prediction_frames)
	observed["lockstep_history"] = _configured(session, config, config.history_slots)
	config.history_slots = 0
	context.equal(session.configure(config), Types.Code.INVALID_CONFIGURATION, "lockstep requires one history slot")

	config.history_slots = 9
	config.max_prediction_frames = 8
	context.equal(session.configure(config), Types.Code.OK, "prediction eight reserves nine slots")
	config.history_slots = 8
	context.equal(session.configure(config), Types.Code.INVALID_CONFIGURATION, "eight slots cannot retain prediction eight")
	config.queue_capacity = 131
	for prediction: int in [128, 129]:
		config.max_prediction_frames = prediction
		config.history_slots = prediction + 1
		observed["prediction_" + str(prediction)] = _configured(session, config, prediction)

	config.max_prediction_frames = 8
	config.history_slots = 9
	config.storage_budget_bytes = config.required_storage_bytes()
	context.equal(session.configure(config), Types.Code.OK, "exact byte reservation accepted")
	config.storage_budget_bytes -= 1
	context.equal(session.configure(config), Types.Code.INVALID_CONFIGURATION, "one byte below reservation rejected")

	var profile: Protocol.Config = Protocol.Config.new()
	profile.desync_interval = 1
	var enabled_peer: Dictionary = _peer_configure(0, profile)
	observed["checksum_interval_one"] = enabled_peer.code == InputEndpoint.Code.OK and enabled_peer.next_checksum_frame == 1
	profile.desync_interval = 0
	var disabled_peer: Dictionary = _peer_configure(0, profile)
	observed["checksum_interval_off"] = disabled_peer.code == InputEndpoint.Code.OK and disabled_peer.next_checksum_frame == 0
	observed["checksum_interval_zero_as_on"] = "disabled" if observed["checksum_interval_off"] else disabled_peer.next_checksum_frame
	profile.desync_interval = 4294967295
	context.equal(Validation.config(profile), true, "largest wire interval accepted")
	profile.desync_interval += 1
	context.equal(Validation.config(profile), false, "wire interval rejects overflow")
	var controls: Lifecycle.Options = Lifecycle.Options.new()
	controls.max_checksum_frames = 0
	observed["checksum_history_zero"] = "accepted" if Lifecycle.valid_options(controls) else "invalid_lifecycle_options"
	controls.max_checksum_frames = 1
	observed["checksum_history_one"] = Lifecycle.valid_options(controls)
	controls.max_checksum_frames = 4096
	context.equal(Lifecycle.valid_options(controls), true, "last checksum history length accepted")
	controls.max_checksum_frames = 4097
	observed["checksum_history_4097"] = Lifecycle.valid_options(controls)
	return observed


func _peer_configure(delay: int, profile: Protocol.Config) -> Dictionary:
	var config: Config = _settings()
	config.local_players = PackedInt32Array([0])
	config.sync_test = false
	config.check_distance = 0
	config.input_delay = delay
	var local: Protocol.Message = Protocol.Message.new()
	local.kind = Protocol.Kind.SYNC_REQUEST
	local.sender_id[0] = 1
	local.session_id[0] = 7
	local.connection_id[0] = 8
	local.config = profile
	local.config.roster[0][0] = 1
	local.config.roster[1][0] = 2
	local.config.input_delay = delay
	var peer: Peer = Peer.new()
	var code: int = peer.configure_expert(config, local, Handshake.Options.new(), InputEndpoint.Options.new())
	var checksums: Dictionary = peer.network_status().checksums
	return { "code": code, "next_checksum_frame": checksums.get("next_frame", -1) }


# Variant carries the accepted integer setting or a semantic rejection.
func _configured(session: Session, config: Config, observed: int) -> Variant:
	var code: int = session.configure(config)
	if code == Types.Code.OK:
		return observed
	return _rejection(code)


# Preserve an unexpected numeric return code for the failed assertion.
func _rejection(code: int) -> Variant:
	return "invalid_session_configuration" if code == Types.Code.INVALID_CONFIGURATION else code
