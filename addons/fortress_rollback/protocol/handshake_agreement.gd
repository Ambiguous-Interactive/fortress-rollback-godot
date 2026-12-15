class_name FortressHandshakeAgreement
extends RefCounted

const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const V = preload("res://addons/fortress_rollback/protocol/protocol_validation.gd")


static func mismatch(ours: T.Message, theirs: T.Message) -> Dictionary:
	var fields: Array[String] = ["min_compat_version", "player_count", "input_width", "fps", "max_prediction", "desync_interval", "features"]
	for field: String in fields:
		# Variant carries the fixed-width integer or owned bytes in a mismatch record.
		var first: Variant = ours.get(field) if field in ["min_compat_version", "features"] else ours.config.get(field)
		var second: Variant = theirs.get(field) if field in ["min_compat_version", "features"] else theirs.config.get(field)
		if first != second:
			return { "field": field, "ours": first, "theirs": second }
	# Input delay is each endpoint's own schedule in the pinned upstream: peers may start
	# their local slots on different delays, so unlike the other Godot session fields it is
	# not compared here. The declared peer delay is learned in the handshake and fixes
	# where that peer's first frame is accepted.
	for field: String in ["input_format", "snapshot_format", "checksum_algorithm", "queue_capacity", "neutral_input", "roster"]:
		if ours.config.get(field) != theirs.config.get(field):
			return { "field": field, "ours": _owned(ours.config.get(field)), "theirs": _owned(theirs.config.get(field)) }
	if theirs.config.input_delay > V.max_input_delay(theirs.config.queue_capacity, theirs.config.max_prediction):
		return { "field": "input_delay", "ours": ours.config.input_delay, "theirs": theirs.config.input_delay }
	if ours.config_digest != theirs.config_digest:
		return { "field": "config_digest", "ours": ours.config_digest.hex_encode(), "theirs": theirs.config_digest.hex_encode() }
	return { }


static func _owned(value: Variant) -> Variant:
	if value is PackedByteArray:
		return value.hex_encode()
	if value is Array:
		var result: Array[String] = []
		for identity: PackedByteArray in value:
			result.append(identity.hex_encode())
		return result
	return value
