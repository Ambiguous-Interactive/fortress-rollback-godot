extends RefCounted

const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const SessionTypes = preload("res://addons/fortress_rollback/core/session_types.gd")
const PLAYERS: int = 3
const OPENING_ROWS: int = 7
const STATUS_WEIGHT: int = 256


static func active(fault: String) -> bool:
	return fault in ["coordinated-drop", "coordinated-drop-status-control"]


static func row(frame: int, player: int, departing_slot: int) -> PackedByteArray:
	var source: int = mini(frame, OPENING_ROWS - 1) if player == departing_slot else frame
	return PackedByteArray([((source * [3, 7, 5][player]) % 8) + 1])


static func status_at(frame: int, player: int, departing_slot: int) -> int:
	return Queue.Status.DISCONNECTED if player == departing_slot and frame >= OPENING_ROWS else Queue.Status.CONFIRMED


static func expected(boundary: int, player_count: int, departing_slot: int, include_status: bool = true) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(8 * (player_count + 1))
	bytes.encode_s64(0, boundary)
	for player: int in player_count:
		var sum: int = 0
		for frame: int in boundary:
			var sample: int = row(frame, player, departing_slot)[0]
			var marker: int = STATUS_WEIGHT if include_status and status_at(frame, player, departing_slot) == Queue.Status.DISCONNECTED else 0
			sum += (sample + marker) * (frame + 1)
		bytes.encode_s64(8 * (player + 1), sum)
	return bytes


static func matches(input: SessionTypes.InputResult, frame: int, player: int, departing_slot: int) -> bool:
	return input.code == SessionTypes.Code.OK and input.bytes == row(frame, player, departing_slot) and input.status == status_at(frame, player, departing_slot)
