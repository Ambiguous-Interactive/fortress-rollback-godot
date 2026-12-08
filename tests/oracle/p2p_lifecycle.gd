extends RefCounted

const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const InputEndpoint = preload("res://addons/fortress_rollback/protocol/input_endpoint.gd")


static func options(scenario: Dictionary) -> L.Options:
	var result: L.Options = L.Options.new()
	result.enabled = scenario.has("lifecycle") or scenario.has("layout")
	if scenario.has("lifecycle"):
		result.quality_report_interval_us = scenario.lifecycle.quality_us
		result.keepalive_interval_us = scenario.lifecycle.keepalive_us
		result.disconnect_notify_us = scenario.lifecycle.notify_us
		result.disconnect_timeout_us = scenario.lifecycle.timeout_us
	elif scenario.has("layout"):
		# Match the oracle defaults for layouts without explicit lifecycle settings.
		# The short layout schedules use this service for checksum comparison.
		result.quality_report_interval_us = 100000000
		result.keepalive_interval_us = 100000000
		result.disconnect_notify_us = 50000000
		result.disconnect_timeout_us = 100000000
	return result


static func wide(bytes: PackedByteArray) -> String:
	var reversed: PackedByteArray = bytes.duplicate()
	reversed.reverse()
	return reversed.hex_encode()


static func semantic(message: T.Message) -> Dictionary:
	match message.kind:
		T.Kind.QUALITY_REPORT:
			return { "kind": "quality_report", "frame_advantage": message.frame_advantage, "ping": wide(message.token) }
		T.Kind.QUALITY_REPLY:
			return { "kind": "quality_reply", "pong": wide(message.token) }
		T.Kind.KEEP_ALIVE:
			return { "kind": "keep_alive" }
		T.Kind.GOODBYE:
			return { "kind": "goodbye", "reason": message.reason }
		T.Kind.CHECKSUM_REPORT:
			return { "kind": "checksum_report", "frame": message.frame, "checksum": message.checksum.hex_encode() }
	return { }


static func metrics(peer: RefCounted, endpoint: int, endpoint_count: int, now_us: int) -> Dictionary:
	var result: Array[Dictionary] = []
	for remote: int in range(endpoint_count):
		if remote == endpoint:
			continue
		var item: Dictionary = { "peer": remote, "error": "NotSynchronized" }
		# Source public stats rejects subsecond elapsed time; preserve its API availability.
		if now_us >= 1000000:
			var id: PackedByteArray = PackedByteArray()
			id.resize(8)
			id.encode_u64(0, remote + 1)
			var remote_endpoint: InputEndpoint = peer._peers[id.hex_encode()]
			var status: Dictionary = remote_endpoint._timing_status()
			item = {
				"peer": remote,
				"error": null,
				"ping": status.round_trip_time_ms,
				"local_frames_behind": status.local_frame_advantage,
				"remote_frames_behind": status.remote_frame_advantage,
			}
		result.append(item)
	return { "frames_ahead": peer._frames_ahead, "peers": result }
