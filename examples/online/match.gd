class_name FortressOnlineMatch
extends RefCounted

const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Protocol = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Handshake = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const Inputs = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const Lifecycle = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const Fallback = preload("res://addons/fortress_rollback/transport/signalfish_fallback.gd")
const RelayTypes = preload("res://addons/fortress_rollback/transport/signalfish_relay_types.gd")
const Simulation = preload("res://examples/offline/simulation.gd")

## Largest packet the transports carry. Input batches are sized to fit it.
const PACKET_BYTES: int = 1024
const NATIVE_TAG_BYTES: int = 16
# One local slot per room participant fits the direct route's datagram budget.
const NATIVE_PACKET_BYTES: int = 1200
const NATIVE_SYNC_TIMEOUT_US: int = 30000000
## Frames a suggestion stays on offer. Latency can recover, and a raise cannot be undone.
const SUGGESTION_FRAMES: int = 600
const REPLAY_FRAMES: int = 36000
const REPLAY_RETRY_CODES: Array[int] = [Types.Code.PREDICTION_STALL, Types.Code.NETWORK_BACKPRESSURE]
## Bounded service rounds per tick. The batch stops early once the transport is idle.
const SERVICE_ROUNDS: int = 8
const DIRECT_SILENCE_US: int = 600000
const WIDE_MESH_SILENCE_US: int = 1200000
const WIDE_MESH_DISCONNECT_US: int = 4000000
## The 2026-12-09 hosted eight-page rooms confirmed at 1.5-1.7 frames/s and
## their longest direct gap was 1.35 s. The 4.3 role room then measured a
## 2.845 s gap on an unaffected link. The reciprocal half is half the full
## watch, so the full window must exceed 5.69 s for the half to cover that gap.
## Rooms above four seats use a 6 s watch (3 s half) and a 16 s expiry, leaving
## 4 s for relay handoff after two windows.
const LARGE_MESH_SILENCE_US: int = 6000000
const LARGE_MESH_DISCONNECT_US: int = 16000000

var game: Simulation = Simulation.new()
var peer: Peer = Peer.new()
var driver: Driver = Driver.new()
var membership: Membership = Membership.new()
var adapter: Adapter = Adapter.new()
var direct: Direct = Direct.new()
var relay: Relay = Relay.new()
var fallback: Fallback = Fallback.new()
var local_slot: int = -1
var failure: String = ""
var latest_event: String = "none"
var stalls: int = 0

## Latest measured delay suggestion for this player, or -1 when there is none to apply.
var suggested_delay: int = -1
## Frame the suggestion arrived on.
var suggested_frame: int = 0
var has_started: bool = false
## Choose before freeze. Keep the GDScript match across validated routing changes.
var follow_transport_plans: bool = false
## Choose before freeze. Captures local canonical state and inputs for diagnostic export.
var capture_trace: bool = false
## Choose before freeze. Retains the first ten minutes of confirmed gameplay at 60 Hz.
var record_replay: bool = false
var has_recorded_replay: bool = false
## Finishing stops local sampling while transport and correction settle the recorded boundary.
var replay_finishing: bool = false
var replay_captured: bool = false
var replay_capture_code: int = Types.Code.NOT_CONFIGURED
var _held: int = -1
var _tokens: int = 0
var _pending: Array[Peer.Packet] = []
var _last_now: int = -1
var _is_servicing: bool = false
var _revision: int = 0
var _native_identity: PackedByteArray
var _relay_only: bool = false
var _follow_replans: bool = false
var _native_sync_started: int = -1


func status() -> Types.Status:
	return driver.status() if driver.uses_native_backend() else peer.status()


## New rooms and sorted full UUID rosters define a fresh application match.
## Domain separation includes the game/config revision; same-room restarts are refused.
static func session_identity(room_id: String, roster: PackedStringArray, native_name: String = "") -> PackedByteArray:
	if not Membership.valid_uuid(room_id) or roster.size() < 2 or roster.size() > 8:
		return PackedByteArray()
	var sorted: PackedStringArray = roster.duplicate()
	sorted.sort()
	for index: int in sorted.size():
		if not Membership.valid_uuid(sorted[index]) or (index > 0 and sorted[index - 1] == sorted[index]):
			return PackedByteArray()
	var profile: String = "fortress-online-integer-v1|delay2|width1|players%d" % sorted.size() if native_name.is_empty() else native_name
	return (profile + "|" + room_id + "|" + "|".join(sorted)).sha256_buffer().slice(0, NATIVE_TAG_BYTES)


## Receive-watch and peer-expiry microseconds for a wide mesh of this size.
## The expiry is the peer session's default below three seats, so callers use
## this budget only for rooms that follow transport plans.
static func wide_mesh_budget(players: int) -> PackedInt32Array:
	if players > 4:
		return PackedInt32Array([LARGE_MESH_SILENCE_US, LARGE_MESH_DISCONNECT_US])
	return PackedInt32Array([WIDE_MESH_SILENCE_US, WIDE_MESH_DISCONNECT_US])


func freeze(client: Object, mesh: Object, roster: PackedStringArray, incarnation: PackedByteArray) -> Error:
	return _freeze_room(client, mesh, roster, incarnation, "")


func freeze_native(client: Object, mesh: Object, roster: PackedStringArray, incarnation: PackedByteArray, native_name: String) -> Error:
	if native_name.is_empty():
		return ERR_INVALID_PARAMETER
	return _freeze_room(client, mesh, roster, incarnation, native_name)


func _freeze_room(client: Object, mesh: Object, roster: PackedStringArray, incarnation: PackedByteArray, native_name: String) -> Error:
	if _is_busy():
		return ERR_BUSY
	_is_servicing = true
	var revision: int = _revision
	var follow_replans: bool = native_name.is_empty() and follow_transport_plans
	var code: Error = _freeze(client, mesh, roster, incarnation, revision, native_name, follow_replans)
	if revision != _revision:
		detach()
		code = ERR_UNAVAILABLE
	elif code == OK:
		_follow_replans = follow_replans
	_is_servicing = false
	return code


func _freeze(client: Object, mesh: Object, roster: PackedStringArray, incarnation: PackedByteArray, revision: int, native_name: String, follow_replans: bool) -> Error:
	if game.x.size() != roster.size():
		return ERR_INVALID_DATA
	var room: String = client.call("get_room_id")
	if revision != _revision:
		return ERR_UNAVAILABLE
	var session_id: PackedByteArray = session_identity(room, roster, native_name)
	if session_id.is_empty():
		return ERR_INVALID_DATA
	var profile: Protocol.Config = Protocol.Config.new()
	profile.player_count = roster.size()
	profile.input_width = 1 if native_name.is_empty() else Driver.Native.INPUT_BYTES
	profile.neutral_input.resize(profile.input_width)
	profile.input_delay = 2 if native_name.is_empty() else 0
	profile.desync_interval = 30 if native_name.is_empty() else 0
	var player: String = client.call("get_player_id")
	if revision != _revision:
		return ERR_UNAVAILABLE
	var code: Error = membership.configure(player, roster, session_id, incarnation, profile)
	if code != OK:
		return code
	local_slot = membership.slot(membership.local_uuid())
	if not native_name.is_empty():
		var endpoints: PackedInt32Array = PackedInt32Array()
		for slot: int in roster.size():
			endpoints.append(0 if slot == local_slot else slot + 1)
		if driver.configure_native(endpoints, game, game.snapshot_bytes()) != Types.Code.OK:
			return ERR_INVALID_DATA
		_native_identity = session_id
		return adapter.attach(client, mesh, membership)
	var config: Config = Config.new()
	config.player_count = profile.player_count
	config.sync_test = false
	config.check_distance = 0
	config.input_delay = 2
	config.max_snapshot_bytes = game.snapshot_bytes()
	config.diagnostic_seed = str(game.rng_state)
	config.diagnostic_version = "fortress-online-integer-v1"
	config.replay_max_frames = REPLAY_FRAMES if record_replay else 0
	if capture_trace:
		config.diagnostic_trace_frames = 120
		config.diagnostic_replay_command = "godot --headless --path . --script scripts/diagnose_trace.gd -- fortress-diagnostics.json"
	config.storage_budget_bytes = config.required_storage_bytes()
	var handshake: Handshake.Options = Handshake.Options.new()
	handshake.timeout_us = 30000000
	handshake.max_packet_bytes = PACKET_BYTES
	var lifecycle: Lifecycle.Options = Lifecycle.Options.new()
	if follow_replans and membership.roster().size() > 2:
		# Allow for bursts of service delay across several links before declaring a route lost.
		lifecycle.disconnect_timeout_us = wide_mesh_budget(membership.roster().size())[1]
	if membership.configure_peer(peer, config, game, handshake, Inputs.Options.new(), lifecycle) != Inputs.Code.OK:
		return ERR_INVALID_DATA
	return adapter.attach(client, mesh, membership, follow_replans)


func start_transport(client: Object, mesh: Object, sdk_config: Object, info: Object, now_us: int) -> Error:
	if _is_busy():
		return ERR_BUSY
	_is_servicing = true
	var revision: int = _revision
	var code: Error = _start_transport(client, mesh, sdk_config, info, now_us, revision)
	if revision != _revision:
		detach()
		code = ERR_UNAVAILABLE
	_is_servicing = false
	return code


func _start_transport(client: Object, mesh: Object, sdk_config: Object, info: Object, now_us: int, revision: int) -> Error:
	if has_started:
		return ERR_UNAVAILABLE
	var route: String = adapter.status().route
	if revision != _revision or route not in ["mesh", "relay", "relay_required"]:
		return ERR_UNAVAILABLE
	_relay_only = route != "mesh" and not _follow_replans
	if driver.uses_native_backend():
		return _start_native_transport(client, mesh, sdk_config, info, now_us, revision)
	var options: Direct.Options = Direct.Options.new()
	options.max_packet_bytes = PACKET_BYTES
	if not _relay_only and not _follow_replans:
		if direct.configure(mesh, membership, adapter, peer, options) != Direct.Code.OK or revision != _revision:
			return ERR_UNAVAILABLE
	var relay_options: Relay.Options = Relay.Options.new()
	relay_options.max_packet_bytes = PACKET_BYTES
	if relay.configure(client, sdk_config, info, membership, adapter, peer, relay_options) != Relay.Code.OK:
		return ERR_UNAVAILABLE
	if revision != _revision:
		return ERR_UNAVAILABLE
	if not _relay_only:
		var fallback_options: Fallback.Options = Fallback.Options.new()
		var wide_mesh: bool = _follow_replans and membership.roster().size() > 2
		fallback_options.direct_silence_us = wide_mesh_budget(membership.roster().size())[0] if wide_mesh else DIRECT_SILENCE_US
		fallback_options.probe_silent_channels = true
		var code: int = fallback.configure_replanning_with_options(direct, relay, membership, adapter, peer, mesh, options, fallback_options) if _follow_replans \
				else fallback.configure(direct, relay, membership, adapter, peer, fallback_options)
		if code != Fallback.Code.OK:
			return ERR_UNAVAILABLE
	if revision != _revision:
		return ERR_UNAVAILABLE
	if peer.begin(now_us, _handshake_tokens()) != Inputs.Code.OK:
		return ERR_UNAVAILABLE
	if revision != _revision:
		return ERR_UNAVAILABLE
	has_started = true
	return OK


func _start_native_transport(client: Object, mesh: Object, sdk_config: Object, info: Object, now_us: int, revision: int) -> Error:
	if now_us < 0:
		return ERR_INVALID_PARAMETER
	var relay_options: Relay.Options = Relay.Options.new()
	relay_options.max_packet_bytes = NATIVE_PACKET_BYTES
	# The native tick services relay both before and after consuming the inbox.
	relay_options.max_receives_per_poll = 64
	if relay.configure_packet_receiver(client, sdk_config, info, membership, adapter, _receive_native, relay_options) != Relay.Code.OK:
		return ERR_UNAVAILABLE
	if not _relay_only:
		var direct_options: Direct.Options = Direct.Options.new()
		direct_options.max_packet_bytes = NATIVE_PACKET_BYTES
		if direct.configure_packet_receiver(mesh, membership, adapter, _receive_native, direct_options) != Direct.Code.OK:
			return ERR_UNAVAILABLE
		if fallback.configure_packet_receiver(direct, relay, membership, adapter, _receive_native) != Fallback.Code.OK:
			return ERR_UNAVAILABLE
	if revision != _revision:
		return ERR_UNAVAILABLE
	_native_sync_started = now_us
	has_started = true
	return OK


func _receive_native(uuid: String, bytes: PackedByteArray) -> int:
	var slot: int = membership.slot(uuid)
	if slot < 0 or slot == local_slot:
		return Inputs.Code.WRONG_SOURCE
	if bytes.size() <= NATIVE_TAG_BYTES or bytes.slice(0, NATIVE_TAG_BYTES) != _native_identity:
		return Inputs.Code.WRONG_CONNECTION
	match driver.receive_native_result(slot + 1, bytes.slice(NATIVE_TAG_BYTES)):
		Driver.Native.ReceiveCode.ACCEPTED:
			return Inputs.Code.OK
		Driver.Native.ReceiveCode.FULL:
			return Inputs.Code.BACKPRESSURE
		_:
			return Inputs.Code.WRONG_CONNECTION


func _tick_native(now_us: int, buttons: int) -> void:
	if not _native_sync_is_live(now_us) or not _service_native(now_us):
		return
	var sample: PackedByteArray = PackedByteArray()
	if driver.scheduled_local_input(local_slot).code == Types.Code.MISSING_LOCAL_INPUT:
		sample.resize(Driver.Native.INPUT_BYTES)
		sample.encode_u32(0, buttons)
	var samples: Array[PackedByteArray] = [sample]
	var result: Driver.StepResult = driver.step_local(now_us, samples)
	if not has_started:
		return
	match result.code:
		Types.Code.OK:
			_native_sync_started = -1
		Types.Code.NOT_SYNCHRONIZED:
			pass
		Types.Code.PREDICTION_STALL:
			_native_sync_started = -1
			stalls += 1
		_:
			var detail: String = driver.native_terminal_detail()
			var cause: int = result.reason if result.code == Types.Code.TERMINATED else result.code
			failure = "Native match ended (%s)." % (Types.reason_text(cause) if detail.is_empty() else detail)
	if failure.is_empty():
		latest_event = "interrupted" if not driver.native_interrupted_endpoints().is_empty() else ("synchronizing" if _native_sync_started >= 0 else "running")
		_service_native(now_us)


func _native_sync_is_live(now_us: int) -> bool:
	if _native_sync_started >= 0 and now_us - _native_sync_started >= NATIVE_SYNC_TIMEOUT_US:
		failure = "Native rollback synchronization timed out."
		return false
	return true


func _service_native(now_us: int) -> bool:
	if _pending.is_empty():
		var roster: PackedStringArray = membership.roster()
		for datagram: Dictionary in driver.drain_native_packets():
			var bytes: PackedByteArray = _native_identity + datagram.bytes
			_pending.append(Peer.Packet.new(membership.identity(roster[datagram.endpoint - 1]), bytes))
	if not _publish_pending(_relay_only, "Native transport queue stopped"):
		return false
	var result: Relay.Result = relay.poll(now_us) if _relay_only else fallback.poll(now_us)
	if not has_started:
		return false
	if result.code not in [Relay.Code.OK, Relay.Code.BACKPRESSURE]:
		failure = _transport_stopped_text("Native transport stopped", result.code)
		return false
	return true


func next_token(_remote_uuid: String = "") -> PackedByteArray:
	_tokens += 1
	var token: PackedByteArray = PackedByteArray()
	token.resize(16)
	token.encode_s64(0, _tokens)
	return token


func _handshake_tokens() -> Array[PackedByteArray]:
	var tokens: Array[PackedByteArray] = []
	for _remote: int in membership.roster().size() - 1:
		tokens.append(next_token())
	return tokens


## Service elapsed protocol deadlines before SDK callbacks, without receiving bytes or advancing gameplay.
func poll_protocol_time(now_us: int) -> bool:
	if _is_busy():
		return has_started and failure.is_empty()
	if not failure.is_empty() or not has_started:
		return false
	if now_us < 0 or now_us < _last_now:
		failure = "Invalid clock or input. Leave and create a new room."
		_interrupt_replay_capture(Types.Code.INVALID_TIME)
		return false
	_last_now = now_us
	_is_servicing = true
	var healthy: bool = _native_sync_is_live(now_us) if driver.uses_native_backend() else _poll_protocol(now_us)
	_is_servicing = false
	if not healthy and not failure.is_empty():
		_interrupt_replay_capture(Types.Code.PROTOCOL_FAILED)
	return healthy


## Conflicting retained local input leaves clocks and service unchanged; retry the original buttons.
func tick(now_us: int, buttons: int) -> void:
	if _is_busy():
		return
	_is_servicing = true
	_tick(now_us, buttons)
	_is_servicing = false
	if not failure.is_empty():
		_interrupt_replay_capture(Types.Code.PROTOCOL_FAILED)


func _tick(now_us: int, buttons: int) -> void:
	if not failure.is_empty() or not has_started:
		return
	if now_us < 0 or now_us < _last_now or buttons < 0 or buttons > 15:
		failure = "Invalid clock or input. Leave and create a new room."
		return
	if _local_input_code(buttons) == Types.Code.INPUT_ALREADY_SUBMITTED:
		return
	_last_now = now_us
	if driver.uses_native_backend():
		_tick_native(now_us, buttons)
		return
	for _batch: int in SERVICE_ROUNDS:
		if not _poll_protocol(now_us):
			break
		if not _service(now_us):
			break
		# An idle route has nothing to deliver, send or wait for. Stop early and
		# leave the rest of the frame's budget to the browser and the game.
		if _pending.is_empty() and (relay.idle() if _relay_only else fallback.idle()):
			break
	if not has_started:
		return
	if failure.is_empty() and replay_finishing:
		if peer._running():
			_finish_replay_boundary(now_us)
	elif failure.is_empty() and peer.network_status().state == "running":
		if _held < 0:
			_held = buttons
		var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(local_slot, peer.status().current_frame, PackedByteArray([_held]))]
		var result: Driver.StepResult = peer.step(now_us, samples)
		if not has_started:
			return
		if result.code == Types.Code.OK:
			_held = -1
			has_recorded_replay = has_recorded_replay or (record_replay and peer.status().current_frame > 0 and peer.status().confirmed_frame >= 0)
		elif result.code in [Types.Code.PREDICTION_STALL, Types.Code.NETWORK_BACKPRESSURE]:
			stalls += 1
		else:
			failure = "Game stopped: %s (code %d). Leave and create a new room." % [Types.reason_text(result.code), result.code]
		if failure.is_empty():
			_service(now_us)
	if has_started:
		_collect_events()


func _local_input_code(buttons: int) -> int:
	if driver.uses_native_backend() or not has_started or not failure.is_empty() or replay_finishing or buttons < 0 or buttons > 15:
		return Types.Code.OK
	var code: int = peer._core._check_advance_limits()
	if code != Types.Code.OK:
		return code
	var candidate: int = _held if _held >= 0 else buttons
	return peer._core.validate_local_input(local_slot, peer.status().current_frame, PackedByteArray([candidate]))


## Stop local gameplay and request final-state evidence while game callbacks remain legal.
## Keep ticking until replay_captured or a non-retryable replay_capture_code; ordinary exports remain available.
func finish_replay() -> int:
	if _is_busy():
		return Types.Code.BUSY
	if not has_started or not failure.is_empty():
		return Types.Code.NOT_SYNCHRONIZED
	if driver.uses_native_backend() or not record_replay:
		return Types.Code.UNSUPPORTED
	if replay_finishing:
		return Types.Code.OK
	if peer.recording_status().omitted_frames > 0:
		return Types.Code.HISTORY_UNAVAILABLE
	replay_finishing = true
	replay_capture_code = Types.Code.PREDICTION_STALL
	return Types.Code.OK


## Resume the live match while final-state capture still needs more work.
func resume_match() -> int:
	if _is_busy():
		return Types.Code.BUSY
	if not can_resume_match():
		return Types.Code.NOT_SYNCHRONIZED
	replay_finishing = false
	replay_capture_code = Types.Code.NOT_CONFIGURED
	return Types.Code.OK


func can_resume_match() -> bool:
	return has_started and failure.is_empty() and _replay_capture_pending() and peer.status().lifecycle == Types.Lifecycle.RUNNING


func _finish_replay_boundary(now_us: int) -> void:
	if not _replay_capture_pending():
		return
	var recovered: Driver.StepResult = peer.recover(now_us)
	if not has_started:
		return
	var code: int = recovered.code
	if code == Types.Code.OK:
		code = peer.capture_replay_boundary().code
		if not has_started:
			return
	replay_capture_code = code
	if recovered.code == Types.Code.OK:
		replay_captured = code == Types.Code.OK
		has_recorded_replay = has_recorded_replay or replay_captured or (peer.replay() != null and peer.replay().frame_count() > 0)
	if peer.status().lifecycle == Types.Lifecycle.TERMINATED:
		failure = "Final replay state could not be captured: %s (code %d). Download the available replay before leaving." % [
			Types.reason_text(peer.status().reason),
			peer.status().reason,
		]
	if failure.is_empty():
		_service(now_us)


## Delay this player's input by one more frame; the other player receives the added frames as ordinary input.
func raise_input_delay() -> int:
	if _is_busy() or replay_finishing:
		return Types.Code.BUSY
	if not has_started or local_slot < 0:
		return Types.Code.NOT_SYNCHRONIZED
	if driver.uses_native_backend():
		return Types.Code.UNSUPPORTED
	return peer.set_input_delay(local_slot, peer.input_delay(local_slot) + 1)


## Apply the latest suggestion. The library only suggests; the game chooses whether to raise.
func apply_suggested_delay() -> int:
	if _is_busy() or replay_finishing:
		return Types.Code.BUSY
	if suggested_delay < 0:
		return Types.Code.INVALID_CONFIGURATION
	var code: int = peer.set_input_delay(local_slot, suggested_delay)
	if code == Types.Code.OK:
		suggested_delay = -1
	return code


func _poll_protocol(now_us: int) -> bool:
	for _attempt: int in 2:
		var code: int = peer.poll(now_us, [] if peer._running() else _handshake_tokens())
		if not has_started:
			return false
		if code not in [Inputs.Code.OK, Inputs.Code.BACKPRESSURE]:
			failure = _protocol_stopped_text(code)
			return false
		_collect_events()
		if not failure.is_empty():
			return false
		if code == Inputs.Code.OK:
			return true
	# A second poll uses the diagnostic space just freed, before buffered receive.
	return true


func _collect_events() -> void:
	for event: Dictionary in peer.drain_events():
		if event.kind != "inputs_received":
			latest_event = event.kind
		if event.kind == "input_delay_recommendation":
			suggested_delay = event.suggested_delay
			suggested_frame = peer.status().current_frame
		if event.kind in ["sync_timeout", "incompatible"] and failure.is_empty():
			failure = "Rollback synchronization failed (%s). Leave and create a new room." % event.kind
	peer.drain_transitions()
	if suggested_delay <= peer.input_delay(local_slot) or peer.status().current_frame - suggested_frame > SUGGESTION_FRAMES:
		suggested_delay = -1
	if peer.status().lifecycle == Types.Lifecycle.TERMINATED and failure.is_empty():
		failure = "Session ended: %s (code %d). Leave and create a new room." % [Types.reason_text(peer.status().reason), peer.status().reason]


func _service(now_us: int) -> bool:
	if _pending.is_empty():
		_pending = peer.drain_outbox()
	if not _publish_pending(_relay_only, "Transport queue stopped"):
		return false
	var result: Relay.Result = relay.poll(now_us, next_token) if _relay_only else fallback.poll(now_us, next_token)
	if not has_started:
		return false
	if result.code not in [Fallback.Code.OK, Fallback.Code.BACKPRESSURE]:
		failure = _transport_stopped_text("Transport stopped", result.code)
		return false
	return true


func _publish_pending(relay_only: bool, failure_prefix: String) -> bool:
	# Transfer a bounded prefix so a full peer drain can exceed the transport queue.
	for _index: int in mini(_pending.size(), SERVICE_ROUNDS):
		var batch: Array[Peer.Packet] = [_pending[0]]
		var accepted: int = relay.enqueue_batch(batch) if relay_only else fallback.enqueue_batch(batch)
		if not has_started:
			return false
		if accepted == Relay.Code.BACKPRESSURE:
			break
		if accepted != Relay.Code.OK:
			failure = _transport_stopped_text(failure_prefix, accepted)
			return false
		_pending.pop_front()
	return true


## Plain-language stop lines keep the numeric code beside the text for tooling
## parity; each enum space renders through its own shared helper.
func _protocol_stopped_text(code: int) -> String:
	return _stopped_text("Protocol stopped", Inputs.reason_text(code), code)


func _transport_stopped_text(prefix: String, code: int) -> String:
	return _stopped_text(prefix, RelayTypes.reason_text(code), code)


func _stopped_text(prefix: String, text: String, code: int) -> String:
	return "%s: %s (code %d). Leave and create a new room." % [prefix, text, code]


func _replay_capture_pending() -> bool:
	return replay_finishing and replay_capture_code in REPLAY_RETRY_CODES


func _interrupt_replay_capture(code: int) -> void:
	if _replay_capture_pending():
		var state: Types.Status = peer.status()
		replay_capture_code = state.reason if state.lifecycle == Types.Lifecycle.TERMINATED and state.reason not in REPLAY_RETRY_CODES else code


func detach_for_protocol_failure(retain_room_mesh: bool) -> void:
	_interrupt_replay_capture(Types.Code.PROTOCOL_FAILED)
	detach(retain_room_mesh)


func detach(retain_room_mesh: bool = false) -> void:
	_interrupt_replay_capture(Types.Code.TERMINATED)
	_revision += 1
	has_started = false
	if driver.uses_native_backend():
		driver.terminate()
	if peer._core != null:
		peer._core.terminate()
	fallback.detach()
	direct.detach()
	relay.detach()
	if not retain_room_mesh:
		adapter.detach()
	_pending.clear()


func _is_busy() -> bool:
	return _is_servicing or peer._has_mutation_guard() or (peer._core != null and peer._core._mutation_code() == Types.Code.BUSY)
