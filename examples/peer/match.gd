class_name FortressPeerExampleMatch
extends RefCounted

const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const Reader = preload("res://addons/fortress_rollback/core/snapshot_reader.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Presentation = preload("res://examples/offline/presentation.gd")
const MAX_PACKETS: int = 256
const TICK_US: int = 16667
const SUGGESTION_FRAMES: int = 600


class Game:
	extends Simulation
	var restores: int = 0
	var is_divergent: bool = false


	func simulate_frame(input_frame: int, inputs: Types.FrameInputs) -> bool:
		if not super.simulate_frame(input_frame, inputs):
			return false
		if is_divergent:
			x[0] = 20 + (x[0] - 20 + 1) % 441
		return true


	func load_state(saved_frame: int, reader: Reader) -> bool:
		var accepted: bool = super.load_state(saved_frame, reader)
		if accepted:
			restores += 1
		return accepted


var sessions: Array[Peer] = []
var games: Array[Game] = []
var presentations: Array[Presentation] = []
var stalls: PackedInt32Array = PackedInt32Array([0, 0])
var last_codes: PackedInt32Array = PackedInt32Array([0, 0])
var latency_ticks: int = 3
var drop_every: int = 7
var reorder: bool = true
var is_partitioned: bool = false
## Confirmed frames each peer records; 0 disables recording.
var replay_frames: int = 0
## Unacknowledged local frames each peer retains before steps report NETWORK_BACKPRESSURE.
var max_pending_frames: int = 128
var now_us: int = 0
var sent: int = 0
var dropped: int = 0
var delivered: int = 0
var failure: int = I.Code.OK
var event_counts: Array[Dictionary] = [{ }, { }]
var latest_events: Array[Dictionary] = [{ }, { }]
## Each peer's latest input_delay_recommendation event; callers may clear it.
var recommendations: Array[Array] = [[], []]
var _suggested_frames: PackedInt64Array = PackedInt64Array([0, 0])
var _tokens: int = 0
var _packets: Array[Dictionary] = []
var _held: PackedInt32Array = PackedInt32Array([-1, -1])
var _ids: Array[PackedByteArray] = [PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0]), PackedByteArray([2, 0, 0, 0, 0, 0, 0, 0])]


## Replace an idle match only after both new peers are ready. Retained old peers stop permanently.
func reset() -> int:
	if _has_operation_guard():
		return I.Code.BUSY
	var next_sessions: Array[Peer] = []
	var next_games: Array[Game] = []
	var next_presentations: Array[Presentation] = []
	for player: int in range(2):
		var config: Config = Config.new()
		config.sync_test = false
		config.check_distance = 0
		config.local_players = PackedInt32Array([player])
		config.input_delay = 2
		config.replay_max_frames = replay_frames
		config.max_snapshot_bytes = Simulation.SNAPSHOT_BYTES
		config.storage_budget_bytes = config.required_storage_bytes()
		var profile: T.Message = T.Message.new()
		profile.kind = T.Kind.SYNC_REQUEST
		profile.sender_id = _ids[player].duplicate()
		profile.connection_id = _ids[player].duplicate()
		profile.session_id[0] = 17
		profile.config.input_delay = 2
		profile.config.desync_interval = 30
		profile.config.roster = [_ids[0].duplicate(), _ids[1].duplicate()]
		var handshake: H.Options = H.Options.new()
		handshake.roundtrips = 2
		var game: Game = Game.new()
		var session: Peer = Peer.new()
		var inputs: I.Options = I.Options.new()
		inputs.max_pending_frames = max_pending_frames
		var code: int = session.configure(config, profile, game, handshake, inputs)
		if code != I.Code.OK:
			return code
		var token: PackedByteArray = PackedByteArray()
		token.resize(16)
		token.encode_s64(0, player + 1)
		code = session.begin(0, [token])
		if code != I.Code.OK:
			return code
		next_sessions.append(session)
		next_games.append(game)
		next_presentations.append(Presentation.new())
	for session: Peer in sessions:
		session.close(maxi(now_us, session.network_status().last_now_us))
	sessions = next_sessions
	games = next_games
	presentations = next_presentations
	_packets.clear()
	stalls = PackedInt32Array([0, 0])
	last_codes = PackedInt32Array([0, 0])
	_held = PackedInt32Array([-1, -1])
	now_us = 0
	sent = 0
	dropped = 0
	delivered = 0
	_tokens = sessions.size()
	failure = I.Code.OK
	event_counts = [{ }, { }]
	latest_events = [{ }, { }]
	recommendations = [[], []]
	_suggested_frames = PackedInt64Array([0, 0])
	is_partitioned = false
	_collect()
	return failure


func _has_operation_guard() -> bool:
	for session: Peer in sessions:
		if session._has_mutation_guard() or (session._core != null and session._core._mutation_code() == Types.Code.BUSY):
			return true
	return false


## Clock and packet faults are explicit; simulation receives only input bytes.
## Invalid controls or conflicting expert-staged samples reject before service and remain retryable.
## Returns an input-endpoint service code or a session input-rejection code; numeric domains overlap.
## A nonzero failure requires reset, even when the return value also names a retryable rejection.
func tick(buttons: PackedInt32Array, can_advance: bool = true) -> int:
	if _has_operation_guard():
		return I.Code.BUSY
	if _stop_terminal_match() or failure != I.Code.OK:
		return failure
	if latency_ticks < 0 or latency_ticks > 120 or drop_every < 0 or drop_every > 1000:
		return I.Code.INVALID_ARGUMENT
	if buttons.size() != 2 or buttons[0] < 0 or buttons[0] > 15 or buttons[1] < 0 or buttons[1] > 15:
		return I.Code.INVALID_ARGUMENT
	if can_advance:
		for player: int in range(sessions.size()):
			var session: Peer = sessions[player]
			if session.status().lifecycle == Types.Lifecycle.TERMINATED:
				continue
			var sample: int = _held[player] if _held[player] != -1 else buttons[player]
			var code: int = session._core.validate_local_input(player, session.status().current_frame, PackedByteArray([sample]))
			if code != Types.Code.OK:
				return code
	now_us += TICK_US
	for session: Peer in sessions:
		if session.status().lifecycle == Types.Lifecycle.TERMINATED:
			continue
		var code: int = session.poll(now_us, [_token()])
		if code != I.Code.OK and session.status().lifecycle != Types.Lifecycle.TERMINATED and failure == I.Code.OK:
			failure = code
		if _stop_terminal_match():
			return failure
	_deliver()
	if _stop_terminal_match():
		return failure
	for player: int in range(sessions.size()):
		var session: Peer = sessions[player]
		if can_advance and session.network_status().state == "running":
			if _held[player] == -1:
				_held[player] = buttons[player]
			var samples: Array[Driver.LocalInput] = [Driver.LocalInput.new(player, session.status().current_frame, PackedByteArray([_held[player]]))]
			var result: Driver.StepResult = session.step(now_us, samples)
			last_codes[player] = result.code
			if result.code == Types.Code.OK:
				_held[player] = -1
				presentations[player].reconcile(games[player])
			elif result.code in [Types.Code.PREDICTION_STALL, Types.Code.NETWORK_BACKPRESSURE]:
				stalls[player] += 1
			elif session.status().lifecycle == Types.Lifecycle.TERMINATED:
				pass
			elif failure == I.Code.OK:
				failure = I.Code.INPUT_FAILED
		if _stop_terminal_match():
			return failure
	_drain_events()
	_collect()
	return failure


func _drain_events() -> void:
	for player: int in range(sessions.size()):
		var session: Peer = sessions[player]
		# Bounded diagnostics must be drained even when simulation stalls.
		for event: Dictionary in session.drain_events():
			var kind: String = event.kind
			event_counts[player][kind] = event_counts[player].get(kind, 0) + 1
			if kind != "inputs_received":
				latest_events[player] = event.duplicate(true)
			if kind == "input_delay_recommendation":
				recommendations[player].clear()
				recommendations[player].append(event.duplicate(true))
				_suggested_frames[player] = session.status().current_frame
		session.drain_transitions()


func _stop_terminal_match() -> bool:
	var has_terminal: bool = false
	for session: Peer in sessions:
		if session.status().lifecycle == Types.Lifecycle.TERMINATED:
			has_terminal = true
	if not has_terminal:
		return false
	if failure == I.Code.OK:
		failure = I.Code.INPUT_FAILED
	for session: Peer in sessions:
		if session.status().lifecycle != Types.Lifecycle.TERMINATED:
			session.close(maxi(now_us, session.network_status().last_now_us))
	_packets.clear()
	_drain_events()
	return true


func queued_packets() -> int:
	return _packets.size()


## Delay one more frame of this player's input; peers receive the added frames as ordinary input.
func raise_input_delay(player: int) -> int:
	if _has_operation_guard():
		return Types.Code.BUSY
	if player < 0 or player >= sessions.size():
		return Types.Code.INVALID_PLAYER
	return sessions[player].set_input_delay(player, sessions[player].input_delay(player) + 1)


## Latest measured raise still useful for a running peer, or -1 when unavailable.
func suggested_input_delay(player: int) -> int:
	if player < 0 or player >= sessions.size() or failure != I.Code.OK or recommendations[player].is_empty():
		return -1
	for session: Peer in sessions:
		if session.status().lifecycle != Types.Lifecycle.RUNNING or session.network_status().state != "running":
			return -1
	var suggested: int = recommendations[player][-1].suggested_delay
	if suggested <= sessions[player].input_delay(player) or sessions[player].status().current_frame - _suggested_frames[player] > SUGGESTION_FRAMES:
		return -1
	return suggested


## The game chooses whether to accept a measured delay; this never lowers the delay.
func apply_suggested_delay(player: int) -> int:
	if _has_operation_guard():
		return Types.Code.BUSY
	var suggested: int = suggested_input_delay(player)
	if suggested < 0:
		return Types.Code.INVALID_CONFIGURATION
	var code: int = sessions[player].set_input_delay(player, suggested)
	if code == Types.Code.OK:
		recommendations[player].clear()
	return code


## Deliberately use different game rules on peer one to demonstrate checksum failure.
func inject_desync() -> void:
	if not _has_operation_guard() and games.size() == 2:
		games[0].is_divergent = true


func _token() -> PackedByteArray:
	_tokens += 1
	var token: PackedByteArray = PackedByteArray()
	token.resize(16)
	token.encode_s64(0, _tokens)
	return token


func _collect() -> void:
	for sender: int in range(sessions.size()):
		for packet: Peer.Packet in sessions[sender].drain_outbox():
			sent += 1
			if is_partitioned or (drop_every > 0 and sent % drop_every == 0) or _packets.size() >= MAX_PACKETS:
				dropped += 1
				continue
			var extra: int = 2 if reorder and sent % 2 == 0 else 0
			_packets.append({ "sender": sender, "due": now_us + (latency_ticks + extra) * TICK_US, "bytes": packet.bytes.duplicate() })


func _deliver() -> void:
	var retained: Array[Dictionary] = []
	for packet: Dictionary in _packets:
		if packet.due > now_us:
			retained.append(packet)
			continue
		var source: int = packet.sender
		if sessions[1 - source].status().lifecycle == Types.Lifecycle.TERMINATED:
			dropped += 1
			continue
		var code: int = sessions[1 - source].receive(packet.bytes, _ids[source], now_us, _token())
		if code != I.Code.OK and sessions[1 - source].status().lifecycle == Types.Lifecycle.TERMINATED:
			delivered += 1
		elif code != I.Code.OK:
			if failure == I.Code.OK:
				failure = code
		else:
			delivered += 1
		if _stop_terminal_match():
			return
	_packets = retained
