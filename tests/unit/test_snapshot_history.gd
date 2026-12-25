extends RefCounted

# Value: protects=bounded transactional snapshots and view lifetime; fails_when=partial save publishes or tags alias; why_new=first production history; seam=none
const History = preload("res://addons/fortress_rollback/core/snapshot_history.gd")
const Writer = preload("res://addons/fortress_rollback/core/snapshot_writer.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["round_trip", "failures", "ownership", "validation", "misuse", "wide_writes", "reusable_reads", "metadata_queries"])


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"round_trip":
			_round_trip(context)
		"failures":
			_failures(context)
		"ownership":
			_ownership(context)
		"validation":
			_validation(context)
		"misuse":
			_misuse(context)
		"wide_writes":
			_wide_writes(context)
		"reusable_reads":
			_reusable_reads(context)
		"metadata_queries":
			_metadata_queries(context)
	context.finish()


func _history() -> RefCounted:
	var history: RefCounted = History.new()
	history.configure(3, 4, 2, 2, 1000, true)
	return history


# The writer copies the caller's bytes without interpreting one step per byte.
# Every width, chunk count and overflow boundary keeps the same written bytes.
func _wide_writes(context: RefCounted) -> void:
	for width: int in [1, 7, 64, 4096]:
		for chunks: int in [1, 3]:
			var capacity: int = width * chunks
			var writer: RefCounted = Writer.new(capacity)
			var expected: PackedByteArray = PackedByteArray()
			for chunk: int in range(chunks):
				var payload: PackedByteArray = PackedByteArray()
				payload.resize(width)
				for index: int in range(width):
					payload[index] = (chunk * 31 + index) & 255
				expected.append_array(payload)
				context.equal(writer.write_bytes(payload), History.Code.OK, "width %d chunk %d accepted" % [width, chunk])
				payload[0] = 99
			context.bytes_equal(writer._written_copy(), expected, 0, "width %d chunks %d write the exact bytes" % [width, chunks])
			context.equal(writer.position().value, capacity, "width %d chunks %d advance the cursor" % [width, chunks])
			context.equal(writer.write_bytes(PackedByteArray([1])), History.Code.OVERFLOW, "width %d chunks %d reject the overflow" % [width, chunks])
			context.bytes_equal(writer._written_copy(), expected, 0, "width %d chunks %d preserve the bytes after the overflow" % [width, chunks])
			context.equal(writer.position().value, capacity, "width %d chunks %d keep the cursor after the overflow" % [width, chunks])


func _checksum(first_byte: int = 0) -> PackedByteArray:
	var checksum: PackedByteArray = PackedByteArray()
	checksum.resize(16)
	checksum[0] = first_byte
	checksum[15] = 255
	return checksum


func _round_trip(context: RefCounted) -> void:
	var history: RefCounted = _history()
	var generations: Array[int] = []
	for frame: int in range(10):
		var save: RefCounted = history.begin_save(frame)
		context.equal(save.code, History.Code.OK, "begin save")
		generations.append(save.generation)
		context.equal(save.writer.write_bytes(PackedByteArray([frame, 0, 1, 2])), History.Code.OK, "exact capacity")
		context.equal(history.finish_save(save.writer, true, _checksum(frame)), History.Code.OK, "publish")
		context.equal(save.writer.status(), History.Code.EXPIRED_VIEW, "writer expires")
		var load_request: RefCounted = history.begin_load(frame, save.generation)
		context.equal(load_request.code, History.Code.OK, "exact tag")
		context.equal(load_request.reader.is_complete(), false, "unread snapshot is incomplete")
		context.bytes_equal(load_request.reader.read_bytes(4).bytes, PackedByteArray([frame, 0, 1, 2]), frame, "canonical bytes")
		context.equal(load_request.reader.is_complete(), true, "exact consumption can be checked before state publication")
		context.equal(history.finish_load(load_request.reader, true), History.Code.OK, "consume entire record")
		context.equal(load_request.reader.is_complete(), false, "expired reader is incomplete")
		context.equal(history.begin_load(frame, save.generation + 1).code, History.Code.HISTORY_UNAVAILABLE, "generation required")
		if frame >= 3:
			context.equal(history.begin_load(frame - 3).code, History.Code.HISTORY_UNAVAILABLE, "overwritten frame")
	for retained_frame: int in range(7, 10):
		var retained: RefCounted = history.begin_load(retained_frame, generations[retained_frame])
		context.equal(retained.code, History.Code.OK, "all three adjacent slots remain present after wrap")
		if retained.code != History.Code.OK:
			continue
		context.bytes_equal(retained.reader.read_bytes(4).bytes, PackedByteArray([retained_frame, 0, 1, 2]), retained_frame, "independent slot bytes")
		context.bytes_equal(retained.checksum, _checksum(retained_frame), retained_frame, "independent slot checksum")
		context.equal(history.finish_load(retained.reader, true), History.Code.OK, "consume retained slot")


func _failures(context: RefCounted) -> void:
	var history: RefCounted = _history()
	var initial: RefCounted = history.begin_save(0)
	initial.writer.write_bytes(PackedByteArray([7]))
	history.finish_save(initial.writer, true, _checksum())
	for failure: String in ["overflow", "callback", "checksum"]:
		var save: RefCounted = history.begin_save(3)
		save.writer.write_bytes(PackedByteArray([1]))
		var expected: int = History.Code.CALLBACK_FAILED
		if failure == "overflow":
			context.equal(save.writer.write_bytes(PackedByteArray([1, 2, 3, 4])), History.Code.OVERFLOW, "overflow")
			context.equal(save.writer.write_bytes(PackedByteArray()), History.Code.OVERFLOW, "sticky overflow")
			expected = History.Code.OVERFLOW
		elif failure == "checksum":
			expected = History.Code.CHECKSUM_WIDTH
		context.equal(history.finish_save(save.writer, failure != "callback", _checksum() if failure != "checksum" else PackedByteArray()), expected, "save failure")
		context.equal(history.begin_load(3).code, History.Code.HISTORY_UNAVAILABLE, "failed save unavailable")
		var load_request: RefCounted = history.begin_load(0)
		context.bytes_equal(load_request.reader.read_bytes(1).bytes, PackedByteArray([7]), 0, "prior slot preserved")
		history.finish_load(load_request.reader, true)
	for width: int in [15, 17]:
		var invalid_checksum: PackedByteArray = PackedByteArray()
		invalid_checksum.resize(width)
		var bad_save: RefCounted = history.begin_save(3)
		context.equal(history.finish_save(bad_save.writer, true, invalid_checksum), History.Code.CHECKSUM_WIDTH, "exact checksum width")
		context.equal(history.inspect(0).code, History.Code.OK, "checksum rejection preserves prior snapshot")
	var trailing: RefCounted = history.begin_load(0)
	context.equal(history.finish_load(trailing.reader, true), History.Code.TRAILING_BYTES, "trailing bytes")
	var underflow: RefCounted = history.begin_load(0)
	context.equal(underflow.reader.read_bytes(2).code, History.Code.UNDERFLOW, "underflow")
	context.equal(underflow.reader.read_bytes(0).code, History.Code.UNDERFLOW, "sticky underflow")
	context.equal(underflow.reader.is_complete(), false, "errored reader is incomplete")
	context.equal(history.finish_load(underflow.reader, true), History.Code.UNDERFLOW, "failed load")


func _ownership(context: RefCounted) -> void:
	var history: RefCounted = _history()
	var save: RefCounted = history.begin_save(0)
	var bytes: PackedByteArray = PackedByteArray([3, 4])
	save.writer.write_bytes(bytes)
	bytes[0] = 99
	var checksum: PackedByteArray = _checksum()
	history.finish_save(save.writer, true, checksum)
	checksum[15] = 0
	context.equal(save.writer.write_bytes(bytes), History.Code.EXPIRED_VIEW, "retained writer")
	context.equal(save.writer.position().code, History.Code.EXPIRED_VIEW, "expired cursor")
	var load_request: RefCounted = history.begin_load(0)
	context.equal(history.begin_save(1).code, History.Code.BUSY, "one active view")
	context.equal(load_request.checksum[15], 255, "owned checksum")
	var result: RefCounted = load_request.reader.read_bytes(2)
	result.bytes[0] = 77
	load_request.reader._bytes[0] = 88
	history.finish_load(load_request.reader, true)
	context.equal(load_request.reader.read_bytes(0).code, History.Code.EXPIRED_VIEW, "retained reader")
	context.equal(load_request.reader.position().code, History.Code.EXPIRED_VIEW, "expired reader cursor")
	var again: RefCounted = history.begin_load(0)
	context.bytes_equal(again.reader.read_bytes(2).bytes, PackedByteArray([3, 4]), 0, "owned reads")
	history.terminate_views()
	context.equal(again.reader.status(), History.Code.EXPIRED_VIEW, "termination expires")


func _validation(context: RefCounted) -> void:
	var history: RefCounted = History.new()
	context.equal(history.begin_save(0).code, History.Code.NOT_CONFIGURED, "unconfigured")
	for values: Array in [[0, 4, 0, 0, 100], [2, 4, 2, 1, 100], [3, 0, 2, 1, 100], [3, 4, 2, 3, 100], [3, 4, 2, 2, 1], [9223372036854775807, 4, 0, 0, 100]]:
		context.equal(history.configure(values[0], values[1], values[2], values[3], values[4]), History.Code.INVALID_CONFIGURATION, "bounds")
	context.equal(history.configure(1, 4, 0, 0, 1000, false), History.Code.OK, "one slot holds zero-window history")
	for frame: int in [-1, 2147483648]:
		context.equal(history.begin_save(frame).code, History.Code.FRAME_RANGE, "save frame bounds")
		context.equal(history.begin_load(frame).code, History.Code.FRAME_RANGE, "load frame bounds")
	context.equal(history.inspect(0).code, History.Code.HISTORY_UNAVAILABLE, "new slot has no saved state")
	var initial: RefCounted = history.begin_save(0)
	initial.writer.write_bytes(PackedByteArray([7]))
	context.equal(history.finish_save(initial.writer, true), History.Code.OK, "initial frame commits")
	var initial_load: RefCounted = history.begin_load(0, initial.generation)
	context.equal(initial_load.code, History.Code.OK, "initial frame is loadable")
	if initial_load.code != History.Code.OK:
		return
	context.bytes_equal(initial_load.reader.read_bytes(1).bytes, PackedByteArray([7]), 0, "initial frame payload")
	context.equal(history.finish_load(initial_load.reader, true), History.Code.OK, "consume initial frame")
	var save: RefCounted = history.begin_save(2147483647)
	save.writer.write_bytes(PackedByteArray())
	context.equal(history.configure(3, 4, 2, 2, 1000), History.Code.BUSY, "configure during view")
	context.equal(history.finish_save(save.writer, true), History.Code.OK, "checksum disabled permits empty snapshot")
	context.equal(history.inspect(0).code, History.Code.HISTORY_UNAVAILABLE, "single slot has been replaced")
	var load_request: RefCounted = history.begin_load(2147483647)
	context.equal(load_request.reader.is_complete(), true, "empty live snapshot is complete")
	context.equal(history.finish_load(load_request.reader, true), History.Code.OK, "empty record")


# Value: protects=stale completion isolation and reconfiguration ownership; fails_when=wrong view closes a live request; why_new=round-trip omits misuse; seam=none
func _misuse(context: RefCounted) -> void:
	var history: RefCounted = _history()
	var initial: RefCounted = history.begin_save(0)
	initial.writer.write_bytes(PackedByteArray([11, 12]))
	context.equal(history.finish_save(initial.writer, true, _checksum()), History.Code.OK, "initial save")
	var replacement: RefCounted = history.begin_save(3)
	context.equal(history.inspect(0).code, History.Code.BUSY, "inspection while request active")
	context.equal(history.finish_save(initial.writer, true, _checksum()), History.Code.EXPIRED_VIEW, "old completion rejected")
	replacement.frame = 999
	replacement.generation = 999
	replacement.writer.write_bytes(PackedByteArray([13]))
	context.equal(history.finish_save(replacement.writer, true, _checksum()), History.Code.OK, "active survives stale completion")
	context.equal(history.inspect(999).code, History.Code.HISTORY_UNAVAILABLE, "metadata mutation not authoritative")
	var owned: RefCounted = history.inspect(3)
	owned.bytes[0] = 99
	owned.checksum[15] = 0
	context.bytes_equal(history.inspect(3).bytes, PackedByteArray([13]), 3, "owned inspection bytes")
	context.equal(history.inspect(3).checksum[15], 255, "owned inspection checksum")
	context.equal(history.configure(0, 4, 2, 2, 1000), History.Code.INVALID_CONFIGURATION, "invalid config")
	context.bytes_equal(history.inspect(3).bytes, PackedByteArray([13]), 3, "invalid config preserves state")
	var failed_load: RefCounted = history.begin_load(3)
	failed_load.reader.read_bytes(1)
	context.equal(history.finish_load(failed_load.reader, false), History.Code.CALLBACK_FAILED, "load callback failure")
	var load_request: RefCounted = history.begin_load(3)
	context.equal(history.finish_load(failed_load.reader, true), History.Code.EXPIRED_VIEW, "stale reader rejected")
	context.equal(load_request.reader.read_bytes(-1).code, History.Code.UNDERFLOW, "negative read")
	context.equal(history.finish_load(load_request.reader, true), History.Code.UNDERFLOW, "negative read sticky")
	var previous_generation: int = owned.generation
	context.equal(history.configure(3, 4, 2, 2, 1000), History.Code.OK, "reconfigure")
	context.equal(history.inspect(3).code, History.Code.HISTORY_UNAVAILABLE, "reconfigure clears history")
	var renewed: RefCounted = history.begin_save(3)
	renewed.writer.write_bytes(PackedByteArray([14]))
	history.finish_save(renewed.writer, true, _checksum())
	context.equal(history.begin_load(3, previous_generation).code, History.Code.HISTORY_UNAVAILABLE, "generation persists across config")
	var final_load: RefCounted = history.begin_load(3)
	final_load.reader.read_bytes(1)
	history.finish_load(final_load.reader, true)


# Value: protects=reusable read ownership and errors; fails_when=copy changes source, cursor or rejected destination; why_new=read_bytes allocates wrappers; seam=none
func _reusable_reads(context: RefCounted) -> void:
	var history: RefCounted = History.new()
	context.equal(history.configure(3, 4096, 2, 2, 65536, true), History.Code.OK, "reusable reader history")
	for width: int in [0, 1, 7, 64, 4096]:
		var payload: PackedByteArray = PackedByteArray()
		payload.resize(width)
		for index: int in width:
			payload[index] = (index * 31 + 7) & 255
		var saved: RefCounted = history.begin_save(0)
		context.equal(saved.writer.write_bytes(payload), History.Code.OK, "write reusable fixture")
		context.equal(history.finish_save(saved.writer, true, _checksum()), History.Code.OK, "publish reusable fixture")
		var loaded: RefCounted = history.begin_load(0)
		context.equal(loaded.reader.has_method("read_into"), true, "reader provides reusable copy")
		if not loaded.reader.has_method("read_into"):
			history.terminate_views()
			return
		var prefix: int = width / 2
		context.bytes_equal(loaded.reader.read_bytes(prefix).bytes, payload.slice(0, prefix), 0, "owned prefix shares cursor")
		var destination: PackedByteArray = PackedByteArray()
		destination.resize(width - prefix)
		destination.fill(255)
		context.equal(loaded.reader.read_into(destination), History.Code.OK, "copy remaining bytes into reusable buffer")
		context.bytes_equal(destination, payload.slice(prefix), 0, "exact reusable suffix")
		context.equal(loaded.reader.position().value, width, "shared cursor advances once")
		context.equal(loaded.reader.is_complete(), true, "reusable copy completes the snapshot")
		context.equal(loaded.reader.read_into(PackedByteArray()), History.Code.OK, "empty copy at end succeeds")
		if not destination.is_empty():
			destination[0] ^= 255
		context.equal(history.finish_load(loaded.reader, true), History.Code.OK, "ordinary completion accepts reusable read")
		context.bytes_equal(history.inspect(0).bytes, payload, 0, "destination does not alias retained snapshot")
		var sentinel: PackedByteArray = PackedByteArray([91])
		context.equal(loaded.reader.read_into(sentinel), History.Code.EXPIRED_VIEW, "completed reusable view expires")
		context.bytes_equal(sentinel, PackedByteArray([91]), 0, "expired copy preserves destination")
		loaded = history.begin_load(0)
		var too_wide: PackedByteArray = PackedByteArray()
		too_wide.resize(width + 1)
		too_wide.fill(91)
		var preserved: PackedByteArray = too_wide.duplicate()
		context.equal(loaded.reader.read_into(too_wide), History.Code.UNDERFLOW, "oversized reusable copy refuses")
		context.bytes_equal(too_wide, preserved, 0, "underflow preserves entire destination")
		context.equal(loaded.reader.position().value, 0, "underflow preserves cursor")
		context.equal(loaded.reader.read_into(PackedByteArray()), History.Code.UNDERFLOW, "reusable error is sticky")
		context.equal(loaded.reader.read_bytes(0).code, History.Code.UNDERFLOW, "sticky error crosses APIs")
		context.equal(history.finish_load(loaded.reader, true), History.Code.UNDERFLOW, "reusable underflow fails completion")
		loaded = history.begin_load(0)
		history.terminate_views()
		context.equal(loaded.reader.read_into(sentinel), History.Code.EXPIRED_VIEW, "termination expires reusable reader")
		context.bytes_equal(sentinel, PackedByteArray([91]), 0, "termination preserves caller bytes")


# Value: protects=snapshot metadata queries and owned copies; fails_when=has_snapshot opens a view or metadata aliases history; why_new=other cases open views; seam=none
func _metadata_queries(context: RefCounted) -> void:
	var unconfigured: RefCounted = History.new()
	context.equal(unconfigured.has_snapshot(0), false, "unconfigured history has no snapshot")
	context.equal(unconfigured.inspect(0).code, History.Code.NOT_CONFIGURED, "unconfigured inspect is typed")
	context.equal(unconfigured.generation_for(0).code, History.Code.NOT_CONFIGURED, "unconfigured generation_for is typed")
	context.equal(unconfigured.retained_checksums().is_empty(), true, "unconfigured retained checksums stay empty")
	var history: RefCounted = _history()
	for frame: int in [-1, 2147483648]:
		context.equal(history.has_snapshot(frame), false, "out-of-range has_snapshot refuses")
		context.equal(history.inspect(frame).code, History.Code.FRAME_RANGE, "inspect refuses out-of-range frame")
		context.equal(history.generation_for(frame).code, History.Code.FRAME_RANGE, "generation_for refuses out-of-range frame")
	context.equal(history.has_snapshot(0), false, "empty history has no snapshot")
	context.equal(history.has_snapshot(2147483647), false, "unwritten max frame has no snapshot")
	context.equal(history.inspect(0).code, History.Code.HISTORY_UNAVAILABLE, "unwritten inspect refuses")
	context.equal(history.generation_for(2147483647).code, History.Code.HISTORY_UNAVAILABLE, "unwritten generation_for refuses")
	context.equal(history.retained_checksums().is_empty(), true, "fresh history exposes no checksums")
	var generations: Array[int] = []
	var payloads: Array[PackedByteArray] = []
	for frame: int in range(5):
		var payload: PackedByteArray = PackedByteArray([frame, 0, 1, 2])
		payloads.append(payload)
		var save: RefCounted = history.begin_save(frame)
		context.equal(save.code, History.Code.OK, "begin metadata save %d" % frame)
		generations.append(save.generation)
		context.equal(save.writer.write_bytes(payload), History.Code.OK, "write metadata payload %d" % frame)
		context.equal(history.finish_save(save.writer, true, _checksum(frame)), History.Code.OK, "publish metadata payload %d" % frame)
	for frame: int in [0, 1, 5]:
		context.equal(history.has_snapshot(frame), false, "evicted or unwritten frame has no snapshot")
	for frame: int in [2, 3, 4]:
		context.equal(history.has_snapshot(frame), true, "retained frame reports a snapshot")
	var entries: Array[Dictionary] = history.retained_checksums()
	context.equal(entries.size(), 3, "ring wrap retains three checksum entries")
	for index: int in entries.size():
		var entry: Dictionary = entries[index]
		var frame: int = index + 2
		context.equal(entry.size(), 3, "retained checksum entry has three fields")
		context.equal(entry.has_all(["frame", "generation", "checksum"]), true, "retained checksum entry names its fields")
		context.equal(typeof(entry["frame"]), TYPE_INT, "retained frame is an integer")
		context.equal(typeof(entry["generation"]), TYPE_INT, "retained generation is an integer")
		context.equal(entry["frame"], frame, "retained checksums sort by frame")
		context.equal(entry["generation"], generations[frame], "retained checksum reports save generation")
		context.equal(typeof(entry["checksum"]), TYPE_PACKED_BYTE_ARRAY, "retained checksum is bytes")
		context.equal(entry["checksum"].size(), 16, "retained checksum has sixteen bytes")
		context.bytes_equal(entry["checksum"], _checksum(frame), frame, "retained checksum keeps exact bytes")
	context.equal(history.has_snapshot(2), true, "metadata query finds retained frame")
	context.equal(history.retained_checksums().size(), 3, "has_snapshot leaves metadata query available")
	var read_probe: RefCounted = history.begin_load(2)
	context.equal(read_probe.code, History.Code.OK, "has_snapshot opens no load view")
	context.bytes_equal(read_probe.reader.read_bytes(4).bytes, payloads[2], 2, "retained load reads original payload")
	context.equal(history.finish_load(read_probe.reader, true), History.Code.OK, "retained load completes after metadata query")
	var inspected: RefCounted = history.inspect(2)
	var generated: RefCounted = history.generation_for(2)
	context.equal(inspected.code, History.Code.OK, "inspect retained frame")
	context.equal(generated.code, History.Code.OK, "generation_for retained frame")
	context.equal(inspected.generation, generations[2], "inspect reports exact generation")
	context.equal(generated.generation, inspected.generation, "generation_for agrees with inspect")
	context.bytes_equal(inspected.bytes, payloads[2], 2, "inspect keeps original payload bytes")
	context.bytes_equal(inspected.checksum, _checksum(2), 2, "inspect keeps original checksum")
	context.bytes_equal(generated.bytes, payloads[2], 2, "generation_for returns original payload bytes")
	context.bytes_equal(generated.checksum, _checksum(2), 2, "generation_for returns original checksum")
	context.equal(history.inspect(2, generations[2]).code, History.Code.OK, "inspect accepts exact generation")
	context.equal(history.inspect(2, generations[2] + 1).code, History.Code.HISTORY_UNAVAILABLE, "inspect rejects wrong generation")
	context.equal(history.inspect(0).code, History.Code.HISTORY_UNAVAILABLE, "inspect rejects overwritten frame")
	context.equal(history.generation_for(1).code, History.Code.HISTORY_UNAVAILABLE, "generation_for rejects overwritten frame")
	var owned_inspect: RefCounted = history.inspect(2)
	owned_inspect.bytes[0] = 200
	owned_inspect.checksum[0] = 200
	owned_inspect.generation = 999
	var owned_generation: RefCounted = history.generation_for(2)
	owned_generation.bytes[0] = 201
	owned_generation.checksum[0] = 201
	owned_generation.generation = 1000
	context.bytes_equal(history.inspect(2).bytes, payloads[2], 2, "inspect bytes are owned copies")
	context.bytes_equal(history.inspect(2).checksum, _checksum(2), 2, "inspect checksum is owned copy")
	context.equal(history.inspect(2).generation, generations[2], "inspect generation is independent")
	context.bytes_equal(history.generation_for(2).bytes, payloads[2], 2, "generation_for bytes are owned copies")
	context.bytes_equal(history.generation_for(2).checksum, _checksum(2), 2, "generation_for checksum is owned copy")
	context.equal(history.generation_for(2).generation, generations[2], "generation_for result is independent")
	var mutable: Array[Dictionary] = history.retained_checksums()
	var changed_entry: Dictionary = mutable[0]
	context.equal(changed_entry["frame"], 2, "first retained entry starts at frame two")
	changed_entry["frame"] = 99
	changed_entry["generation"] = 99
	var changed_bytes: PackedByteArray = changed_entry["checksum"]
	changed_bytes[0] = 99
	changed_entry["checksum"] = changed_bytes
	mutable[0] = changed_entry
	var fresh: Array[Dictionary] = history.retained_checksums()
	context.equal(fresh[0]["frame"], 2, "mutated metadata dictionary cannot rename a frame")
	context.equal(fresh[0]["generation"], generations[2], "mutated metadata dictionary cannot change generation")
	context.bytes_equal(fresh[0]["checksum"], _checksum(2), 2, "mutated metadata bytes cannot alter checksum")
	mutable.clear()
	context.equal(history.retained_checksums().size(), 3, "clearing returned array cannot erase retained metadata")
	context.equal(history.has_snapshot(2), true, "metadata mutation cannot remove snapshot")
	context.equal(history.inspect(2).code, History.Code.OK, "metadata mutation cannot invalidate inspect")
	var replacing: RefCounted = history.begin_save(0)
	context.equal(replacing.code, History.Code.OK, "begin replacement save after metadata queries")
	context.equal(history.has_snapshot(2), false, "has_snapshot refuses while a save view is active")
	context.equal(history.inspect(2).code, History.Code.BUSY, "inspect refuses while a save view is active")
	context.equal(history.generation_for(2).code, History.Code.BUSY, "generation_for refuses while a save view is active")
	context.equal(history.retained_checksums().is_empty(), true, "save view hides retained checksum metadata")
	context.equal(history.inspect(-1).code, History.Code.FRAME_RANGE, "frame range outranks busy inspection")
	context.equal(replacing.writer.write_bytes(payloads[0]), History.Code.OK, "replacement save writes original payload")
	context.equal(history.finish_save(replacing.writer, true, _checksum(5)), History.Code.OK, "replacement save completes unaffected")
	var after_replace: Array[Dictionary] = history.retained_checksums()
	context.equal(after_replace.size(), 3, "replacement keeps three retained checksums")
	context.equal(after_replace[0]["frame"], 0, "replacement inserts frame zero in sorted position")
	context.equal(after_replace[0]["generation"], replacing.generation, "replacement records its new generation")
	context.bytes_equal(after_replace[0]["checksum"], _checksum(5), 0, "replacement records its exact checksum")
	context.equal(after_replace[1]["frame"], 2, "replacement evicts only the overwritten slot")
	context.equal(after_replace[2]["frame"], 4, "replacement keeps later retained frame")
	context.equal(history.has_snapshot(3), false, "replacement overwrites the prior frame three slot")
	context.equal(history.inspect(3).code, History.Code.HISTORY_UNAVAILABLE, "overwritten frame metadata is unavailable")
	context.bytes_equal(history.inspect(0).bytes, payloads[0], 0, "replacement saves owned payload bytes")
	context.equal(history.inspect(0).generation, replacing.generation, "replacement generation is visible")
	context.bytes_equal(history.inspect(0).checksum, _checksum(5), 0, "replacement checksum is visible")
	var active_read: RefCounted = history.begin_load(2)
	context.equal(active_read.code, History.Code.OK, "begin active load after metadata queries")
	context.equal(history.has_snapshot(2), false, "has_snapshot refuses while a load view is active")
	context.equal(history.inspect(2).code, History.Code.BUSY, "inspect refuses while a load view is active")
	context.equal(history.generation_for(2).code, History.Code.BUSY, "generation_for refuses while a load view is active")
	context.equal(history.retained_checksums().is_empty(), true, "load view hides retained checksum metadata")
	context.bytes_equal(active_read.reader.read_bytes(4).bytes, payloads[2], 2, "active load still reads retained payload")
	context.equal(history.finish_load(active_read.reader, true), History.Code.OK, "active load completes despite metadata refusal")
	context.equal(history.retained_checksums().size(), 3, "load completion restores checksum metadata")
	context.bytes_equal(history.inspect(2).checksum, _checksum(2), 2, "load view leaves retained checksum intact")
	var prior_generations: Array[int] = generations.duplicate()
	prior_generations.append(replacing.generation)
	context.equal(history.configure(3, 4, 2, 2, 1000), History.Code.OK, "reconfigure clears history")
	for frame: int in [0, 2, 4]:
		context.equal(history.has_snapshot(frame), false, "reconfigured history has no retained snapshot")
	context.equal(history.inspect(0).code, History.Code.HISTORY_UNAVAILABLE, "reconfigured inspect is unavailable")
	context.equal(history.generation_for(2).code, History.Code.HISTORY_UNAVAILABLE, "reconfigured generation_for is unavailable")
	context.equal(history.retained_checksums().is_empty(), true, "reconfigured history exposes no retained checksums")
	var renewed: RefCounted = history.begin_save(0)
	context.equal(renewed.code, History.Code.OK, "renewed save after reconfigure")
	context.equal(renewed.generation > replacing.generation, true, "reconfigured save exceeds the latest prior generation")
	context.equal(renewed.writer.write_bytes(PackedByteArray([9, 8, 7, 6])), History.Code.OK, "renewed save writes payload")
	context.equal(history.finish_save(renewed.writer, true, _checksum(9)), History.Code.OK, "renewed save publishes")
	context.equal(history.has_snapshot(0), true, "renewed frame reports snapshot")
	context.equal(history.has_snapshot(2), false, "reconfigured old frame stays absent")
	var renewed_entries: Array[Dictionary] = history.retained_checksums()
	context.equal(renewed_entries.size(), 1, "renewed history exposes only new checksum metadata")
	context.equal(renewed_entries[0]["frame"], 0, "renewed metadata names frame zero")
	context.equal(renewed_entries[0]["generation"], renewed.generation, "renewed metadata names new generation")
	context.bytes_equal(renewed_entries[0]["checksum"], _checksum(9), 0, "renewed metadata keeps exact checksum")
	context.bytes_equal(history.inspect(0).bytes, PackedByteArray([9, 8, 7, 6]), 0, "renewed inspect returns new bytes")
	for old_generation: int in prior_generations:
		context.equal(history.inspect(0, old_generation).code, History.Code.HISTORY_UNAVAILABLE, "prior generation %d is refused after reconfigure" % old_generation)
		context.equal(history.begin_load(0, old_generation).code, History.Code.HISTORY_UNAVAILABLE, "prior generation %d cannot load the renewed slot" % old_generation)
	var disabled: RefCounted = History.new()
	context.equal(disabled.configure(2, 4, 1, 1, 1000, false), History.Code.OK, "configure checksum-free history")
	var disabled_save: RefCounted = disabled.begin_save(0)
	context.equal(disabled_save.code, History.Code.OK, "begin checksum-free save")
	context.equal(disabled_save.writer.write_bytes(PackedByteArray([5, 5, 5, 5])), History.Code.OK, "write checksum-free payload")
	context.equal(disabled.finish_save(disabled_save.writer, true, _checksum(7)), History.Code.OK, "checksum-free save ignores caller checksum")
	context.equal(disabled.has_snapshot(0), true, "checksum-free snapshot is retained")
	var disabled_inspect: RefCounted = disabled.inspect(0)
	context.equal(disabled_inspect.code, History.Code.OK, "checksum-free inspect succeeds")
	context.equal(disabled_inspect.generation, disabled_save.generation, "checksum-free inspect names generation")
	context.equal(disabled_inspect.checksum.is_empty(), true, "checksum-free inspect carries no checksum")
	context.bytes_equal(disabled_inspect.bytes, PackedByteArray([5, 5, 5, 5]), 0, "checksum-free inspect returns payload")
	context.equal(disabled.generation_for(0).checksum.is_empty(), true, "checksum-free generation_for carries no checksum")
	context.equal(disabled.retained_checksums().is_empty(), true, "checksum-free history omits disabled checksum entries")
	context.equal(disabled.configure(2, 4, 1, 1, 1000, true), History.Code.OK, "enable checksums on reconfigure")
	context.equal(disabled.has_snapshot(0), false, "enabled reconfigure clears checksum-free snapshot")
	context.equal(disabled.retained_checksums().is_empty(), true, "enabled reconfigure starts without metadata")
	var enabled_save: RefCounted = disabled.begin_save(0)
	context.equal(enabled_save.code, History.Code.OK, "begin enabled checksum save")
	context.equal(enabled_save.writer.write_bytes(PackedByteArray([5, 5, 5, 5])), History.Code.OK, "write enabled checksum payload")
	context.equal(disabled.finish_save(enabled_save.writer, true, _checksum(8)), History.Code.OK, "enabled checksum save publishes")
	var enabled_entries: Array[Dictionary] = disabled.retained_checksums()
	context.equal(enabled_entries.size(), 1, "enabled checksum save exposes metadata")
	context.equal(enabled_entries[0]["frame"], 0, "enabled metadata names its frame")
	context.equal(enabled_entries[0]["generation"], enabled_save.generation, "enabled metadata names its generation")
	context.equal(enabled_entries[0]["checksum"].size(), 16, "enabled metadata carries sixteen bytes")
	context.bytes_equal(enabled_entries[0]["checksum"], _checksum(8), 0, "enabled metadata keeps exact checksum")
	context.bytes_equal(disabled.inspect(0).checksum, _checksum(8), 0, "enabled inspect returns exact checksum")
	var caps: RefCounted = History.new()
	context.equal(caps.configure(65536, 1, 0, 0, 67108864), History.Code.OK, "maximum slot cap is accepted")
	context.equal(caps.configure(65537, 1, 0, 0, 67108864), History.Code.INVALID_CONFIGURATION, "slot cap plus one is rejected")
	context.equal(caps.configure(1, 16777216, 0, 0, 67108864), History.Code.OK, "maximum snapshot byte cap is accepted")
	context.equal(caps.configure(1, 16777217, 0, 0, 67108864), History.Code.INVALID_CONFIGURATION, "snapshot byte cap plus one is rejected")
	context.equal(caps.configure(1, 1024, 0, 0, 67108864), History.Code.OK, "maximum storage budget is accepted")
	context.equal(caps.configure(1, 1024, 0, 0, 67108865), History.Code.INVALID_CONFIGURATION, "storage budget cap plus one is rejected")
