extends SceneTree

const Stream = preload("res://addons/fortress_rollback/core/spectator_stream.gd")
const Spectator = preload("res://addons/fortress_rollback/core/spectator_session.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")


class Game:
	extends RefCounted
	var transcript: Array[Array] = []
	var records_statuses: bool = false
	var state: int = 0
	var canonical: Array[int] = []


	func save_state(_frame: int, _writer: RefCounted) -> Driver.SaveResult:
		return Driver.SaveResult.new(false)


	func load_state(_frame: int, _reader: RefCounted) -> bool:
		return false


	func simulate_frame(frame: int, inputs: Types.FrameInputs) -> bool:
		var row: Array[int] = [frame]
		if inputs.size().value < 2 or inputs.size().value > 8:
			return false
		for player: int in range(inputs.size().value):
			var input: Types.InputResult = inputs.read(player)
			if input.code != Types.Code.OK or input.bytes.size() != 1:
				return false
			if input.status not in [Spectator.Queue.Status.CONFIRMED, Spectator.Queue.Status.DISCONNECTED]:
				return false
			if not records_statuses and input.status != Spectator.Queue.Status.CONFIRMED:
				return false
			row.append(input.bytes[0])
			if records_statuses:
				row.append(input.status)
			state = (state * 17 + input.bytes[0] + input.status * 31 + frame) % 1000000007
		if records_statuses:
			row.append(state)
		transcript.append(row)
		canonical.append(state)
		return true


func _initialize() -> void:
	if "--host-loss" in OS.get_cmdline_user_args():
		var turns: Array[Dictionary] = _host_loss(OS.get_cmdline_user_args())
		print("FORTRESS_SPECTATOR_TRACE " + JSON.stringify([turns]))
		quit(0 if not turns.is_empty() else 2)
		return
	var traces: Array[Dictionary] = []
	var reordered: bool = "--reordered" in OS.get_cmdline_user_args()
	var statuses: bool = "--statuses" in OS.get_cmdline_user_args()
	var roster: bool = reordered or statuses or "--roster" in OS.get_cmdline_user_args()
	var delayed: bool = roster or "--delayed" in OS.get_cmdline_user_args()
	var mutate_input: bool = "--mutate-input" in OS.get_cmdline_user_args()
	var configurations: Array[Vector2i] = []
	for players: int in range(2, 9) if roster else range(2, 3):
		configurations.append(Vector2i(players, players - 1))
		if statuses:
			for reserved_slot: int in range(players - 1):
				configurations.append(Vector2i(players, reserved_slot))
	for case_id: int in range(configurations.size() * 8):
		var players: int = configurations[case_id / 8].x
		var reserved_slot: int = configurations[case_id / 8].y
		var workload: int = case_id % 8
		if reordered and workload >= 4:
			continue
		var capacity: int = (4 if delayed else 2) + (workload / 2) % 2
		var preplay: bool = workload < 4
		var delay: int = (1 if preplay else capacity - 1) if delayed else 0
		var speed: int = 1 + workload % 2
		var config: Config = Config.new()
		config.player_count = players
		config.spectator = true
		config.local_players = PackedInt32Array()
		config.sync_test = false
		config.check_distance = 0
		config.max_prediction_frames = 0
		config.queue_capacity = capacity
		config.history_slots = 1
		config.max_snapshot_bytes = 8
		config.storage_budget_bytes = config.required_storage_bytes()
		var viewer: Spectator = Spectator.new()
		if viewer.configure(config) != Types.Code.OK or viewer.set_playback(delay, 1, speed) != Types.Code.OK:
			quit(2)
			return
		var game: Game = Game.new()
		game.records_statuses = statuses
		var driver: Driver = Driver.new(viewer, game)
		var observations: Array[Dictionary] = [_observe(viewer)]
		var service_observations: Array[Dictionary] = [_policy(viewer)]
		var cycles: Array[Dictionary] = []
		var empty: Array[Driver.LocalInput] = []
		var held_row: Array[PackedByteArray] = []
		var deliveries: Array[Array] = []
		for frame: int in range(12):
			var sample: int = (1 - frame % 2) if mutate_input and frame < 2 else frame % 2
			var row: Array[PackedByteArray] = []
			for player: int in range(players):
				row.append(PackedByteArray([(frame * 17 + player * 31 + frame * player) % 256 if roster else (sample if player == 0 else 0)]))
			if roster and "--mutate-player" in OS.get_cmdline_user_args():
				var held: PackedByteArray = row[players - 1]
				row[players - 1] = row[players - 2]
				row[players - 2] = held
			var row_statuses: PackedByteArray = PackedByteArray()
			if statuses:
				row[reserved_slot] = PackedByteArray([0])
				row_statuses.resize(players)
				row_statuses.fill(Spectator.Queue.Status.CONFIRMED)
				row_statuses[reserved_slot] = Spectator.Queue.Status.CONFIRMED if "--mutate-status" in OS.get_cmdline_user_args() else Spectator.Queue.Status.DISCONNECTED
				if "--mutate-status-slot" in OS.get_cmdline_user_args():
					row_statuses[reserved_slot] = Spectator.Queue.Status.CONFIRMED
					row_statuses[(reserved_slot + 1) % players] = Spectator.Queue.Status.DISCONNECTED
			if statuses and frame == 1:
				var first_row: Array[PackedByteArray] = []
				for player: int in range(players):
					first_row.append(PackedByteArray([0 if player == reserved_slot else player * 31]))
				if viewer.receive_host_frame(0, first_row, row_statuses).code != Types.Code.OK:
					quit(2)
					return
			if reordered:
				if frame % 2 == 0:
					held_row = row
				else:
					var order: Array[int] = [frame, frame, frame - 1, frame - 1]
					if "--mutate-delivery" in OS.get_cmdline_user_args():
						order = [frame - 1, frame]
					for delivered: int in order:
						if viewer.receive_host_frame(delivered, row if delivered == frame else held_row).code != Types.Code.OK:
							quit(2)
							return
						deliveries.append([delivered, 0])
			elif (not statuses or frame > 0) and viewer.receive_host_frame(frame, row, row_statuses).code != Types.Code.OK:
				quit(2)
				return
			observations.append(_observe(viewer))
			service_observations.append(_policy(viewer))
			# Preserve preplay backlog; the second case starts before filling a complete ring.
			var full: bool = viewer.host_frontier() - viewer.status().current_frame + 1 == capacity
			var service: bool = full if delayed else ((preplay and frame % capacity == capacity - 1) or (not preplay and frame % capacity == 0))
			if (frame % 2 == 1 if reordered else service) or frame == 11:
				while viewer.recommended_steps() > 0:
					var before: Dictionary = _policy(viewer)
					var advice: int = viewer.recommended_steps()
					for _step: int in range(advice):
						if driver.step(frame, empty).code != Types.Code.OK:
							quit(2)
							return
						observations.append(_observe(viewer))
					cycles.append({ "before": before, "steps": advice, "after": _policy(viewer) })
				service_observations.append(_policy(viewer))
				if driver.step(frame, empty).code != Types.Code.PREDICTION_STALL:
					quit(2)
					return
				observations.append(_observe(viewer))
		traces.append(
			{
				"capacity": capacity,
				"preplay": preplay,
				"speed": speed,
				"observations": observations,
				"transcript": game.transcript,
				"service_observations": service_observations,
				"cycles": cycles,
			}
		)
		if delayed:
			traces[-1]["delay"] = delay
		if roster:
			traces[-1]["players"] = players
		if statuses:
			traces[-1]["reserved_slot"] = reserved_slot
		if reordered:
			traces[-1]["reordered"] = true
			traces[-1]["deliveries"] = deliveries
			traces[-1]["canonical"] = game.canonical
	print("FORTRESS_SPECTATOR_TRACE " + JSON.stringify(traces))
	quit(0)


func _observe(viewer: Spectator) -> Dictionary:
	var buffer: Array[Array] = []
	for index: int in range(viewer._host_tags.size()):
		var row: Array[int] = []
		row.resize(viewer._config.player_count)
		row.fill(0)
		if viewer._host_tags[index] >= 0:
			for player: int in range(viewer._config.player_count):
				row[player] = viewer._host_rows[index][player]
		buffer.append(row)
	var backlog: int = viewer.host_frontier() - viewer.status().current_frame + 1
	var available: int = maxi(0, backlog - viewer.playback_policy()[0])
	return {
		"current": viewer.status().current_frame - 1,
		"received": viewer.host_frontier(),
		"tags": Array(viewer._host_tags),
		"inputs": buffer,
		"backlog": backlog,
		"advice": viewer.recommended_steps(),
		"catchup": available > viewer.playback_policy()[1],
	}


func _policy(viewer: Spectator) -> Dictionary:
	var observed: Dictionary = _observe(viewer)
	return { "current": observed.current, "backlog": observed.backlog, "advice": observed.advice, "catchup": observed.catchup }


# Value: protects=confirmed callbacks and state across host expiry; fails_when=early or extra advance; why_new=source playback keeps the host live; seam=none
func _host_loss(arguments: PackedStringArray) -> Array[Dictionary]:
	var config: Config = Config.new()
	config.spectator = true
	config.local_players = PackedInt32Array()
	config.sync_test = false
	config.check_distance = 0
	config.max_prediction_frames = 0
	config.queue_capacity = 5
	config.history_slots = 1
	config.max_snapshot_bytes = 8
	config.storage_budget_bytes = config.required_storage_bytes()
	var identity: PackedByteArray = "spectator timeout oracle fixture".to_ascii_buffer()
	var key: PackedByteArray = PackedByteArray()
	key.resize(32)
	var digest: PackedByteArray = Stream.configuration_digest(config, "seed", "timeout-oracle")
	var stream: Stream = Stream.new()
	var timeout: int = 99998 if "--early-expiry" in arguments else 100000
	if stream.configure(config, identity, key, digest, 0, timeout, 128) != Types.Code.OK:
		return []
	if stream.receive_packet(Stream.encode_offer(identity, digest, 2, 1, key), 0) != Types.Code.OK:
		return []
	var viewer: Spectator = stream.playback_session()
	if viewer.set_playback(1, 1, 1) != Types.Code.OK:
		return []
	for frame: int in range(5):
		var row: Array[PackedByteArray] = [PackedByteArray([frame * 17]), PackedByteArray([frame * 18 + 31])]
		if stream.receive_packet(stream.encode_row(frame, row), 0) != Types.Code.OK:
			return []
	viewer.drain_events()
	var game: Game = Game.new()
	var driver: Driver = Driver.new(viewer, game)
	var turns: Array[Dictionary] = []
	var empty: Array[Driver.LocalInput] = []
	for time: int in [59999, 60001, 99999, 100000, 100001, 100002, 100003, 100004]:
		var prior_calls: int = game.transcript.size()
		var service_first: bool = time == 100000 and "--service-before-expiry" in arguments
		var step: Driver.StepResult
		if service_first:
			step = driver.step(time, empty)
		var poll: int = stream.poll(time)
		if not service_first and time != 60001:
			step = driver.step(time, empty)
		var status: Types.Status = viewer.status()
		var events: Array[Array] = []
		var drained: Array[RefCounted] = viewer.drain_events()
		if step != null:
			drained.append_array(step.events)
		for event: Spectator.Event in drained:
			events.append([Spectator.EventKind.keys()[event.kind], event.frame, Types.Code.keys()[event.reason]])
		var canonical: PackedByteArray = PackedByteArray()
		canonical.resize(8)
		canonical.encode_u32(0, game.transcript.size())
		canonical.encode_u32(4, game.state)
		var playback: Dictionary = viewer.playback_status()
		var turn: Dictionary = {
			"time_us": time,
			"current": status.current_frame,
			"frontier": viewer.host_frontier(),
			"state": canonical.hex_encode(),
			"callbacks": game.transcript.slice(prior_calls),
			"step": Types.Code.keys()[step.code] if step != null else null,
			"events": events,
			"lifecycle": Types.Lifecycle.keys()[status.lifecycle],
			"reason": Types.Code.keys()[status.reason],
			"poll": Types.Code.keys()[poll],
			"buffered": playback.buffered_frames,
			"playable": playback.playable_frames,
			"complete": viewer.is_complete(),
		}
		turns.append(turn)
	return turns
