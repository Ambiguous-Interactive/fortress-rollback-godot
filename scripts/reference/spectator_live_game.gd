extends RefCounted

const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
var frame: int = 0
var sums: PackedInt64Array = PackedInt64Array()
# Observer count deliberately survives game save/restore.
var simulation_calls: int = 0


func _init(player_count: int = 2) -> void:
	sums.resize(player_count)


func canonical_bytes() -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(8 * (sums.size() + 1))
	bytes.encode_s64(0, frame)
	for player: int in sums.size():
		bytes.encode_s64(8 * (player + 1), sums[player])
	return bytes


static func sha256(bytes: PackedByteArray) -> PackedByteArray:
	var hash: HashingContext = HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(bytes)
	return hash.finish()


func save_state(saved_frame: int, writer: RefCounted) -> Driver.SaveResult:
	var bytes: PackedByteArray = canonical_bytes()
	return Driver.SaveResult.new(saved_frame == frame and writer.write_bytes(bytes) == 0, sha256(bytes).slice(0, 16))


func load_state(saved_frame: int, reader: RefCounted) -> bool:
	var result: RefCounted = reader.read_bytes(8 * (sums.size() + 1))
	if result.code != 0 or result.bytes.decode_s64(0) != saved_frame:
		return false
	frame = saved_frame
	for player: int in sums.size():
		sums[player] = result.bytes.decode_s64(8 * (player + 1))
	return true


func simulate_frame(current_frame: int, inputs: RefCounted) -> bool:
	simulation_calls += 1
	if current_frame != frame:
		return false
	for player: int in sums.size():
		var sample: RefCounted = inputs.read(player)
		var marker: int = 256 if sample.status == Queue.Status.DISCONNECTED else 0
		sums[player] += (sample.bytes[0] + marker) * (frame + 1)
	frame += 1
	return true
