extends RefCounted

# Value: protects=explicit local trace consent and owned exports; fails_when=Ready ignores consent or disabled rooms retain payloads; seam=production freeze and report
const Fixture = preload("res://tests/unit/test_online_example.gd")
const Match = preload("res://examples/online/match.gd")
const Scene = preload("res://examples/online/online.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"consent",
			"capture",
			"replay",
			"replay_stall",
			"replay_finish",
			"replay_finish_empty",
			"replay_finish_synchronizing",
			"replay_finish_interrupted",
			"replay_finish_terminal_reason",
			"replay_finish_at_cap",
			"replay_finish_past_cap",
			"replay_finish_cancel",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	if name == "consent":
		var node: Node2D = Scene.new()
		Engine.get_main_loop().root.add_child(node)
		if not node.is_node_ready():
			node._ready()
		var toggle: CheckBox = node.get("trace_checkbox")
		var replay_toggle: CheckBox = node.get("replay_checkbox")
		context.equal(replay_toggle != null, true, "online example offers separate replay consent")
		if replay_toggle != null:
			context.equal(replay_toggle.button_pressed, false, "recording defaults off")
			context.equal(node.replay_button.disabled, true, "no recording before gameplay")
			replay_toggle.button_pressed = true
			node._ready_player()
			context.equal(node.controller.game_match.record_replay, true, "Ready forwards recording choice")
			context.equal(node.controller.game_match.capture_trace, false, "recording does not enable diagnostic payloads")
		context.equal(toggle != null, true, "online example offers explicit trace consent")
		if toggle != null:
			context.equal(toggle.button_pressed, false, "payload capture defaults off")
			toggle.button_pressed = true
			node._ready_player()
			context.equal(node.controller.game_match.capture_trace, true, "Ready forwards user choice before freezing")
			node.controller.has_readied = true
			node._update_status()
			context.equal(toggle.disabled, true, "capture choice freezes at Ready")
			if replay_toggle != null:
				context.equal(replay_toggle.disabled, true, "recording choice freezes at Ready")
			node.controller.has_readied = false
			node._update_status()
			context.equal(toggle.disabled, false, "fresh room permits a new choice")
		node.free()
	elif name.begins_with("replay"):
		_replay(context, name)
	else:
		for enabled: bool in [false, true]:
			var client: Fixture.Client = Fixture.Client.new()
			client.local = Fixture.U
			var mesh: Fixture.DirectFixture.FakeMesh = Fixture.DirectFixture.FakeMesh.new()
			var game: Match = Match.new()
			context.equal("capture_trace" in game, true, "local opt-in is available")
			if not "capture_trace" in game:
				client.free()
				mesh.free()
				continue
			game.capture_trace = enabled
			context.equal(game.freeze(client, mesh, PackedStringArray([Fixture.U, Fixture.V]), PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8])), OK, "freeze trace configuration")
			var report: Dictionary = game.peer.diagnostics()
			context.equal(game.peer.replay(), null, "trace choice alone never records gameplay")
			context.equal(report.has("trace"), enabled, "disabled capture retains no game payload")
			if enabled:
				context.equal(report.trace.max_frames, 120, "bounded two-second canonical window")
				context.equal(report.trace.seed, "1701", "actual application seed")
				context.equal(report.trace.application_version, "fortress-online-integer-v1", "game version matches session domain")
				context.equal(
					report.trace.replay_command,
					"godot --headless --path . --script scripts/diagnose_trace.gd -- fortress-diagnostics.json",
					"capture supplies the actual offline reproduction command",
				)
				report.trace.seed = "caller edit"
				context.equal(game.peer.diagnostics().trace.seed, "1701", "export owns metadata")
			game.detach()
			client.free()
			mesh.free()
	context.finish()


# Value: protects=confirmed recording without diagnostic consent; fails_when=recording is empty, predicted, or lost on failure; seam=real two-peer game.
func _replay(context: RefCounted, mode: String) -> void:
	var helper: RefCounted = Fixture.new()
	var fixtures: Array[Dictionary] = []
	var small_cap: bool = mode in ["replay_finish_at_cap", "replay_finish_past_cap"]
	for uuid: String in [Fixture.U, Fixture.V]:
		var client: Fixture.Client = Fixture.Client.new()
		client.local = uuid
		var mesh: Fixture.DirectFixture.FakeMesh = Fixture.DirectFixture.FakeMesh.new()
		var transport: Fixture.MeshFixture.Transport = Fixture.MeshFixture.Transport.new()
		transport.local = uuid
		mesh.transport = transport
		var game: Match = Match.new()
		context.equal("record_replay" in game, true, "recording configuration is available")
		if not "record_replay" in game:
			client.free()
			mesh.free()
			return
		game.set("record_replay", true)
		context.equal(game.freeze(client, mesh, PackedStringArray([Fixture.U, Fixture.V]), PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8])), OK, "freeze replay without trace")
		context.equal(game.peer.diagnostics().has("trace"), false, "recording retains no diagnostic payload window")
		context.equal(game.peer.replay().game_seed(), "1701", "replay seed remains available without trace")
		context.equal(game.peer.replay().game_version(), "fortress-online-integer-v1", "replay identifies game revision")
		if small_cap:
			game.peer._core._config.replay_max_frames = 3
		var plan: Fixture.MembershipFixture.Plan = Fixture.MembershipFixture.Plan.new()
		plan.data.peers = [{ "player_id": Fixture.V if uuid == Fixture.U else Fixture.U, "initiate": uuid == Fixture.U }]
		client.session_plan.emit(plan)
		var config: Fixture.RelayFixture.SDKConfig = Fixture.RelayFixture.SDKConfig.new()
		config.max_buffered_bytes = 4096
		config.max_outbound_frame_bytes = 4096
		var info: Fixture.RelayFixture.Info = Fixture.RelayFixture.Info.new()
		context.equal(game.start_transport(client, mesh, config, info, 0), OK, "start recorded match")
		fixtures.append({ "driver": game, "client": client, "mesh": mesh, "transport": transport, "config": config, "info": info })
	if mode in ["replay_finish_empty", "replay_finish_synchronizing"]:
		_empty_finish(context, fixtures, helper, mode == "replay_finish_synchronizing")
		return
	if mode == "replay_stall":
		_stalled_start(context, fixtures, helper)
		return
	if small_cap:
		_finish_at_recording_limit(context, fixtures, helper, mode == "replay_finish_past_cap")
		return
	for frame: int in 100:
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(frame * 16667, Fixture.Simulation.RIGHT)
		helper._deliver(fixtures)
	if mode == "replay_finish_cancel":
		_cancel_finish(context, fixtures, helper)
		return
	if mode in ["replay_finish_interrupted", "replay_finish_terminal_reason"]:
		_interrupted_finish(context, fixtures, mode == "replay_finish_terminal_reason")
		return
	if mode == "replay_finish":
		var ending: Match = fixtures[1].driver
		var boundary: int = ending.peer.status().current_frame
		context.equal(ending.finish_replay(), Match.Types.Code.OK, "request final capture before teardown")
		context.equal(ending.finish_replay(), Match.Types.Code.OK, "finishing is idempotent")
		for frame: int in range(100, 130):
			helper._deliver(fixtures)
			for fixture: Dictionary in fixtures:
				fixture.driver.tick(frame * 16667, Fixture.Simulation.LEFT)
		context.equal(ending.peer.status().current_frame, boundary, "finish consumes no more local frames")
		context.equal(ending.failure, "", "finishing keeps callbacks and transport legal")
		context.equal(ending.replay_captured, true, "finishing captures after final confirmation and correction")
		context.equal(ending.replay_capture_code, Match.Types.Code.OK, "capture result is explicit")
		context.equal(ending.peer.replay().checksum(boundary), Fixture.Simulation.checksum(ending.game.canonical_bytes()), "capture binds final corrected online state")
		context.equal(ending.raise_input_delay(), Match.Types.Code.BUSY, "finish cannot publish added local delay inputs")
	var node: Node2D = Scene.new()
	Engine.get_main_loop().root.add_child(node)
	if not node.is_node_ready():
		node._ready()
	for fixture: Dictionary in fixtures:
		node.controller.game_match = fixture.driver
		context.equal(fixture.driver.failure, "", "recorded match remains healthy")
		context.equal(fixture.driver.has_recorded_replay, true, "download enabled after confirmed gameplay")
		var bytes: PackedByteArray = node.replay_bytes()
		var recording: Replay = Replay.new()
		context.equal(recording.decode(bytes), Replay.DecodeCode.OK, "exported bytes decode as replay")
		context.equal(bytes.decode_u16(4), 6 if fixture.driver.replay_captured else 5, "only successful explicit capture adds terminal evidence")
		context.equal(recording.frame_count() > 50, true, "actual confirmed gameplay is recorded")
		context.equal(recording.frame_count() <= fixture.driver.peer.status().current_frame, true, "recording excludes unsimulated inputs")
		if recording.frame_count() > 20:
			context.equal(recording.inputs(20).read(0).bytes, PackedByteArray([Fixture.Simulation.RIGHT]), "recorded original keyboard input")
		fixture.driver.detach()
		context.equal(node.replay_bytes(), bytes, "ended match remains downloadable until Leave")
		node._update_status()
		context.equal(node.replay_button.disabled, false, "ended recording button remains enabled")
		fixture.mesh.free()
		fixture.client.free()
	var before_leave: PackedByteArray = node.replay_bytes()
	node._leave()
	context.equal(node.replay_bytes(), before_leave, "Leave retains the last recording alongside diagnostics")
	node.free()


# Value: protects=resuming a pending replay finish; fails_when=the Finish control locks a healthy match; seam=playable two-peer match.
func _cancel_finish(context: RefCounted, fixtures: Array[Dictionary], helper: RefCounted) -> void:
	var leader: Match = fixtures[0].driver
	var follower: Match = fixtures[1].driver
	for tick: int in range(100, 105):
		follower.poll_protocol_time(tick * 16667)
		follower._service(tick * 16667)
		leader.tick(tick * 16667, Fixture.Simulation.LEFT)
		helper._deliver(fixtures)
	var boundary: int = leader.status().current_frame
	context.equal(boundary > follower.status().current_frame + 2, true, "the leader needs inputs beyond the follower's delay")
	var node: Node2D = Scene.new()
	Engine.get_main_loop().root.add_child(node)
	if not node.is_node_ready():
		node._ready()
	node.controller.game_match = leader
	node.controller.state = "playing"
	node._update_status()
	node.finish_replay_button.pressed.emit()
	for tick: int in range(105, 109):
		follower.poll_protocol_time(tick * 16667)
		follower._service(tick * 16667)
		leader.tick(tick * 16667, Fixture.Simulation.LEFT)
		helper._deliver(fixtures)
	context.equal(leader.replay_capture_code, Match.Types.Code.PREDICTION_STALL, "the selected boundary still needs remote inputs")
	context.equal(leader.status().current_frame, boundary, "pending Finish stops local advancement")
	var before: PackedByteArray = node.replay_bytes()
	var outbox_count: int = fixtures[0].transport.routed.size()
	node._update_status()
	context.equal(node.finish_replay_button.disabled, true, "Finish stays disabled during a pending capture")
	context.equal(node.resume_match_button.visible, true, "Resume is available during a pending capture")
	node.resume_match_button.pressed.emit()
	context.equal(leader.replay_finishing, false, "resuming releases the pending capture")
	context.equal(node.replay_bytes(), before, "resuming preserves the confirmed recording")
	context.equal(leader.status().current_frame, boundary, "the resume action does not advance simulation")
	context.equal(fixtures[0].transport.routed.size(), outbox_count, "the resume action sends no packets")
	for tick: int in range(109, 120):
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(tick * 16667, Fixture.Simulation.LEFT)
		helper._deliver(fixtures)
	context.equal(leader.status().current_frame > boundary, true, "the resumed match advances live input")
	node._update_status()
	context.equal(node.finish_replay_button.disabled, false, "the player can request Finish again")
	node.finish_replay_button.pressed.emit()
	boundary = leader.status().current_frame
	for tick: int in range(120, 140):
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(tick * 16667, Fixture.Simulation.LEFT)
		helper._deliver(fixtures)
	context.equal(leader.replay_captured, true, "the second Finish captures its new boundary")
	var resumed_input: Match.Types.InputResult = leader.peer.replay().inputs(boundary - 1).read(leader.local_slot)
	context.equal(resumed_input.bytes, PackedByteArray([Fixture.Simulation.LEFT]), "the final replay includes original resumed input")
	context.equal(leader.peer.replay().checksum(boundary), Fixture.Simulation.checksum(leader.game.canonical_bytes()), "the final checksum matches the live state")
	node._update_status()
	context.equal(node.finish_replay_button.disabled, true, "a completed capture keeps its ending")
	context.equal(node.resume_match_button.visible, false, "settled Finish does not offer resumption")
	for fixture: Dictionary in fixtures:
		fixture.driver.detach()
		fixture.mesh.free()
		fixture.client.free()
	node.free()


# Value: protects=live gameplay beyond the replay limit; fails_when=unavailable capture stops sampling; seam=two-peer match and online controls.
func _finish_at_recording_limit(context: RefCounted, fixtures: Array[Dictionary], helper: RefCounted, past_cap: bool) -> void:
	var node: Node2D = Scene.new()
	Engine.get_main_loop().root.add_child(node)
	if not node.is_node_ready():
		node._ready()
	var game: Match = fixtures[0].driver
	node.controller.game_match = game
	node.controller.state = "playing"
	var cap: int = game.peer.recording_status().capacity_frames
	var target: int = cap + int(past_cap)
	var round: int = 0
	while round < 100 and game.status().current_frame < target:
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(round * 16667, Fixture.Simulation.RIGHT)
		helper._deliver(fixtures)
		round += 1
	var frame: int = game.status().current_frame
	var recording: Match.Types.RecordingStatus = game.peer.recording_status()
	context.equal(frame, target, "live frame at the requested recording boundary")
	context.equal(recording.omitted_frames, int(past_cap), "recording cap excludes only later frames")
	node._update_status()
	context.equal(node.finish_replay_button.disabled, past_cap, "Finish replay reflects live boundary availability")
	var before: PackedByteArray = node.replay_bytes()
	if past_cap:
		context.equal(recording.finalized_frames, cap, "complete prefix remains recorded")
		context.equal(node.replay_button.disabled, false, "the existing replay remains downloadable")
		context.equal(game.finish_replay(), Match.Types.Code.HISTORY_UNAVAILABLE, "past-cap capture returns without finishing")
		context.equal(game.replay_finishing, false, "refused capture leaves gameplay active")
	else:
		node.finish_replay_button.pressed.emit()
		context.equal(game.replay_finishing, true, "the exact cap still allows final capture")
	for tick: int in range(round, round + 12):
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(tick * 16667, Fixture.Simulation.LEFT)
		helper._deliver(fixtures)
	if past_cap:
		context.equal(game.status().current_frame > frame, true, "new local inputs still advance the match")
		context.equal(node.replay_bytes(), before, "later gameplay preserves the original downloadable recording")
	else:
		context.equal(game.status().current_frame, frame, "legal finish holds the exact recording boundary")
		context.equal(game.replay_captured, true, "exact-cap capture includes final state")
		context.equal(game.peer.replay().checksum(cap), Fixture.Simulation.checksum(game.game.canonical_bytes()), "the recording binds the live ending")
	for fixture: Dictionary in fixtures:
		fixture.driver.detach()
		fixture.mesh.free()
		fixture.client.free()
	node.free()


# Value: protects=late recording availability; fails_when=repair-only stalls hide confirmed replay rows; seam=actual delayed first input packets.
func _stalled_start(context: RefCounted, fixtures: Array[Dictionary], helper: RefCounted) -> void:
	for round: int in 20:
		for fixture: Dictionary in fixtures:
			fixture.driver._service(round)
		helper._deliver(fixtures)
	var initial: Array[Array] = []
	for fixture: Dictionary in fixtures:
		context.equal(fixture.driver.peer.network_status().state, "running", "handshake completes before gameplay")
		fixture.driver.tick(100, Fixture.Simulation.RIGHT)
		initial.append(fixture.transport.routed.duplicate(true))
		fixture.transport.routed.clear()
	for round: int in 30:
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(101 + round, Fixture.Simulation.LEFT)
			fixture.transport.routed.clear()
	for index: int in 2:
		context.equal(fixtures[index].driver.stalls > 0, true, "initial remote input is withheld past prediction stall")
		context.equal(fixtures[index].driver.has_recorded_replay, false, "no replay available before any remote input")
		fixtures[index].transport.routed.append_array(initial[index])
	helper._deliver(fixtures)
	for fixture: Dictionary in fixtures:
		var before: int = fixture.driver.peer.status().current_frame
		fixture.driver.tick(200, Fixture.Simulation.LEFT)
		var recording: Replay = fixture.driver.peer.replay()
		context.equal(fixture.driver.peer.status().current_frame > before, true, "first remote input permits a completed advance")
		context.equal(recording.frame_count() > 0, true, "late first actual input records a repaired prefix")
		context.equal(fixture.driver.has_recorded_replay, true, "download becomes available after the initial prediction stall")
		fixture.driver.detach()
		fixture.mesh.free()
		fixture.client.free()


# Value: protects=frame-zero final evidence before and after synchronization; fails_when=unfinished handshake or empty v6 loses the download; seam=two-peer finish and UI bytes.
func _empty_finish(context: RefCounted, fixtures: Array[Dictionary], helper: RefCounted, before_sync: bool) -> void:
	if not before_sync:
		for round: int in 20:
			for fixture: Dictionary in fixtures:
				fixture.driver._service(round)
			helper._deliver(fixtures)
	var node: Node2D = Scene.new()
	Engine.get_main_loop().root.add_child(node)
	if not node.is_node_ready():
		node._ready()
	for fixture: Dictionary in fixtures:
		node.controller.game_match = fixture.driver
		node.controller.state = "playing"
		node._update_status()
		context.equal(fixture.driver.peer.network_status().state == "running", not before_sync, "finish starts at the selected handshake boundary")
		context.equal(fixture.driver.peer.status().current_frame, 0, "empty finish has no gameplay inputs")
		context.equal(node.finish_replay_button.disabled, false, "frame-zero finish remains available")
		context.equal(node.replay_bytes().is_empty(), true, "ordinary empty v5 does not create a download")
		context.equal(node.replay_button.disabled, true, "empty v5 has no available recording")
		node._finish_replay()
		if before_sync:
			fixture.driver.tick(0, Fixture.Simulation.RIGHT)
			context.equal(fixture.driver.replay_capture_code, Match.Types.Code.PREDICTION_STALL, "capture remains pending while the handshake cannot finish")
	for round: int in 20:
		for fixture: Dictionary in fixtures:
			fixture.driver.tick(100 + round, Fixture.Simulation.RIGHT)
		helper._deliver(fixtures)
	for fixture: Dictionary in fixtures:
		node.controller.game_match = fixture.driver
		context.equal(fixture.driver.peer.network_status().state, "running", "peer handshake completes while finish is queued")
		context.equal(fixture.driver.peer.status().current_frame, 0, "queued finish submits no local gameplay")
		context.equal(fixture.driver.replay_captured, true, "empty replay captures its real initial boundary")
		context.equal(fixture.driver.has_recorded_replay, true, "captured empty replay is available")
		node._update_status()
		context.equal(node.replay_button.disabled, false, "captured empty replay enables Download")
		var bytes: PackedByteArray = node.replay_bytes()
		var recording: Replay = Replay.new()
		context.equal(recording.decode(bytes), Replay.DecodeCode.OK, "empty final-checksummed download decodes")
		if not bytes.is_empty():
			context.equal(bytes.decode_u16(4), 6, "empty final-checksummed download uses v6")
			context.equal(recording.frame_count(), 0, "download retains the empty input prefix")
			context.equal(recording.checksum(0), Fixture.Simulation.checksum(fixture.driver.game.canonical_bytes()), "download binds actual boundary zero")
		fixture.driver.failure = "Connection lost after final capture."
		context.equal(node.replay_bytes(), bytes, "failure retains empty final evidence")
		node._leave()
		context.equal(node.replay_bytes(), bytes, "Leave retains empty final evidence")
		node._update_status()
		context.equal(node.replay_button.disabled, false, "ended empty recording remains downloadable")
		fixture.mesh.free()
		fixture.client.free()
	node.free()


# Value: protects=terminal final-capture result and prior confirmed download; fails_when=route failure leaves capture pending; seam=active peer teardown
func _interrupted_finish(context: RefCounted, fixtures: Array[Dictionary], retryable_reason: bool) -> void:
	for index: int in fixtures.size():
		var fixture: Dictionary = fixtures[index]
		var game: Match = fixture.driver
		var original: PackedByteArray = game.peer.replay().to_bytes()
		context.equal(game.peer.replay().frame_count() > 0, true, "control has a confirmed recording")
		context.equal(game.finish_replay(), Match.Types.Code.OK, "queue final capture")
		if retryable_reason:
			var reason: int = Match.Types.Code.PREDICTION_STALL if index == 0 else Match.Types.Code.NETWORK_BACKPRESSURE
			game.peer._core.terminate(reason)
			game.detach()
			context.equal(game.status().reason, reason, "the peer keeps its terminal cause for diagnostics")
		elif index == 0:
			game.adapter.detach()
			game.tick(100 * 16667, Fixture.Simulation.LEFT)
			context.equal(game.failure.is_empty(), false, "route failure stops service")
		else:
			game.detach()
		var expected: int = Match.Types.Code.PROTOCOL_FAILED if index == 0 and not retryable_reason else Match.Types.Code.TERMINATED
		context.equal(game.replay_capture_code, expected, "terminal outcome replaces pending capture")
		context.equal(game.replay_captured, false, "interruption cannot manufacture final evidence")
		context.equal(game.peer.replay().to_bytes(), original, "confirmed recording remains downloadable")
		game.detach()
		context.equal(game.replay_capture_code, expected, "cleanup preserves first capture outcome")
		fixture.mesh.free()
		fixture.client.free()
