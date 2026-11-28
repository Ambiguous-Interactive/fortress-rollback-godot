extends RefCounted

var _state: ColorRect


func attach(host: Node) -> void:
	_add_rect(host, 16.0, Color.RED)
	_state = _add_rect(host, 80.0, Color.LIME)


func present(canonical: PackedByteArray) -> void:
	var hash: HashingContext = HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(canonical)
	var digest: PackedByteArray = hash.finish()
	_state.color = Color8(64 + (digest[0] >> 1), 64 + (digest[1] >> 1), 64 + (digest[2] >> 1))


func _add_rect(host: Node, x: float, fill: Color) -> ColorRect:
	var marker: ColorRect = ColorRect.new()
	marker.position = Vector2(x, 16.0)
	marker.size = Vector2(48.0, 48.0)
	marker.color = fill
	host.add_child(marker)
	return marker
