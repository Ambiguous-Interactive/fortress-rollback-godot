extends "res://tests/oracle/p2p_trace.gd"

# gdlint: disable=max-returns

const WIDTH: int = 64
const SLOTS: int = 3
const ROWS: int = 4
# 60 envelope/flight bytes, a three-slot sender list and four seven-byte statuses.
const PACKET_BOUND: int = 60 + SLOTS + 7 * (SLOTS + 1) + SLOTS * WIDTH * ROWS


func _initialize() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if args.size() != 1:
		_fail("expected flight audit input")
		return
	var parsed: Variant = JSON.parse_string(args[0])
	if not parsed is Array or parsed.size() != 2:
		_fail("flight audit input shape")
		return
	var results: Array[Dictionary] = []
	for flight: Variant in parsed:
		if not flight is Array or flight.size() != ROWS + 1:
			_fail("flight audit row count")
			return
		for row: Variant in flight:
			if not row is Array or row.size() != SLOTS:
				_fail("flight audit slot count")
				return
			for sample: Variant in row:
				if not sample is String or sample.length() != 2 * WIDTH or sample.hex_decode().hex_encode() != sample:
					_fail("flight audit sample")
					return
		var result: Dictionary = _audit(flight)
		if result.is_empty():
			return
		results.append(result)
	print("FORTRESS_P2P_FLIGHT_BOUND " + JSON.stringify(results))
	quit(0)


func _audit(flight: Array) -> Dictionary:
	var scenario: Dictionary = { "format": 1, "players": SLOTS + 1, "input_delay": 0, "max_prediction": 8, "input_width": WIDTH, "layout": [SLOTS, 1], "operations": [] }
	if not _start(scenario, PACKET_BOUND):
		return { }
	for frame: int in range(ROWS + 1):
		for slot: int in range(SLOTS):
			if not _step(slot, flight[frame][slot]):
				return { }
		if not _step(SLOTS, "00".repeat(WIDTH)):
			return { }
	var full: int = _flight_after_step(ROWS - 1)
	var fitting: int = _flight_after_step(ROWS - 2)
	var next: int = _flight_after_step(ROWS)
	if full < 0 or fitting < 0 or next < 0:
		_fail("missing boundary flight")
		return { }
	var wire: PackedByteArray = raw_packets[full].duplicate()
	var smaller_wire: PackedByteArray = raw_packets[fitting].duplicate()
	var clipped: Dictionary = packets[next].semantic
	var expected: Array[String] = []
	for frame: int in range(ROWS):
		expected.append("".join(flight[frame]))
	if packets[full].semantic.frames != expected or clipped.frames != expected or wire.size() != PACKET_BOUND or raw_packets[next].size() != PACKET_BOUND:
		_fail("boundary flight or next send clipping")
		return { }
	var accepted_before: int = peers[1].status().confirmed_frame
	if not _operation({ "kind": "deliver", "packet": full, "now_us": records.size() + 1 }, records.size()):
		return { }
	if not _step(SLOTS, "00".repeat(WIDTH)):
		return { }
	var accepted_after: int = peers[1].status().confirmed_frame
	if accepted_before != -1 or accepted_after != ROWS - 1:
		_fail("accepted packet confirmation")
		return { }
	if not _confirmed_matches(flight, ROWS):
		return { }

	# Run the lower budget with and without the refused flight. Both runs
	# must continue through prediction, delivery of the smaller flight and repair.
	var after_refusal: Dictionary = _receiver_run(scenario, flight, smaller_wire, wire)
	if after_refusal.is_empty():
		return { }
	var control: Dictionary = _receiver_run(scenario, flight, smaller_wire, PackedByteArray())
	if after_refusal != control:
		_fail("Godot refusal changed subsequent gameplay")
		return { }
	return {
		"encoded_packet_bytes": wire.size(),
		"rows": ROWS,
		"accepted_packet_bound": PACKET_BOUND,
		"refused_packet_bound": PACKET_BOUND - 1,
		"refused_code": "INVALID_PACKET",
		"confirmed_before": accepted_before,
		"confirmed_after_accept": accepted_after,
		"confirmed_after_refusal": after_refusal.confirmed,
		"speculative_state": after_refusal.speculative_state,
		"repaired_state": after_refusal.repaired_state,
		"repaired_confirmed_frame": after_refusal.repaired_confirmed_frame,
	}


func _receiver_run(scenario: Dictionary, flight: Array, fitting: PackedByteArray, refused: PackedByteArray) -> Dictionary:
	_reset_model()
	if not _start(scenario, PACKET_BOUND - 1):
		return { }
	for frame: int in range(ROWS + 1):
		if not _step(SLOTS, "00".repeat(WIDTH)):
			return { }
	var peer: Peer = peers[1]
	var before_frame: int = peer.status().current_frame
	var before_confirmation: int = peer.status().confirmed_frame
	var before_state: PackedByteArray = games[1].game.bytes()
	var remote: String = _id(0).hex_encode()
	var before_receipt: int = peer.network_status().peers[remote].last_received_frame
	if not refused.is_empty() and peer.receive_and_poll(refused, _id(0), records.size() + 1) != I.Code.INVALID_PACKET:
		_fail("Godot accepted a packet above its configured bound")
		return { }
	if (
		(
			before_receipt != -1 or before_confirmation != -1 or peer.status().current_frame != before_frame \
					or peer.status().confirmed_frame != before_confirmation
			or peer.network_status().peers[remote].last_received_frame != before_receipt
		) \
				or games[1].game.bytes() != before_state
		or peer.confirmed_inputs(0) != null or not peer.drain_outbox().is_empty()
	):
		_fail("oversize Godot packet changed receive history")
		return { }
	if not _step(SLOTS, "00".repeat(WIDTH)):
		return { }
	if peer.status().confirmed_frame != before_confirmation or peer.confirmed_inputs(0) != null:
		_fail("oversize Godot packet staged a confirmed input")
		return { }
	var speculative: String = games[1].game.bytes().hex_encode()
	if peer.receive_and_poll(fitting, _id(0), records.size() + 1) != I.Code.OK or not _step(SLOTS, "00".repeat(WIDTH)):
		_fail("Godot could not resume from a fitting flight")
		return { }
	if not _confirmed_matches(flight, ROWS - 1):
		return { }
	var requests: Array = records[-1].requests
	if requests.is_empty() or requests[0].kind != "load" or requests[0].frame != 0:
		_fail("fitting flight did not repair frame zero")
		return { }
	var result: Dictionary = {
		"confirmed": before_confirmation,
		"speculative_state": speculative,
		"repaired_state": games[1].game.bytes().hex_encode(),
		"repaired_confirmed_frame": peer.status().confirmed_frame,
	}
	_reset_model()
	return result


func _confirmed_matches(flight: Array, row_count: int) -> bool:
	if peers[1].status().confirmed_frame != row_count - 1:
		_fail("accepted packet confirmation")
		return false
	for frame: int in range(row_count):
		var confirmed: Types.FrameInputs = peers[1].confirmed_inputs(frame)
		for slot: int in range(SLOTS):
			if confirmed == null or confirmed.read(slot).bytes.hex_encode() != flight[frame][slot]:
				_fail("accepted packet original input")
				return false
	return true


func _reset_model() -> void:
	for storage: Array in [peers, games, packets, raw_packets, records, slots_of, owner_of, staged, delays]:
		storage.clear()


func _step(slot: int, sample: String) -> bool:
	return _operation({ "kind": "step", "peer": slot, "bytes": sample, "now_us": records.size() + 1 }, records.size())


func _flight_after_step(frame: int) -> int:
	var step: Dictionary = records[(SLOTS + 1) * frame + SLOTS - 1]
	for packet_id: int in step.outgoing:
		if packets[packet_id].semantic.kind == "input":
			return packet_id
	return -1
