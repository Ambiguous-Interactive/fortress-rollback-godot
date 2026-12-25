class_name FortressProtocolReader
extends RefCounted

var valid: bool = true
var _bytes: PackedByteArray
var _offset: int = 0


func _init(bytes: PackedByteArray, owned: bool = false, start_offset: int = 0) -> void:
	_bytes = bytes if owned else bytes.duplicate()
	_offset = start_offset
	if _offset < 0 or _offset > _bytes.size():
		valid = false


func remaining() -> int:
	if not valid or _offset < 0 or _offset > _bytes.size():
		return 0
	return _bytes.size() - _offset


func take(width: int) -> PackedByteArray:
	if not valid or width < 0 or width > remaining():
		valid = false
		return PackedByteArray()
	var result: PackedByteArray = _bytes.slice(_offset, _offset + width)
	_offset += width
	return result


func number(width: int, signed_value: bool = false) -> int:
	if not valid or width > remaining():
		valid = false
		return 0
	var value: int = 0
	match width:
		1:
			value = _bytes.decode_u8(_offset)
		2:
			value = _bytes.decode_s16(_offset) if signed_value else _bytes.decode_u16(_offset)
		4:
			value = _bytes.decode_s32(_offset) if signed_value else _bytes.decode_u32(_offset)
		8:
			value = _bytes.decode_s64(_offset) if signed_value else _bytes.decode_u64(_offset)
		_:
			valid = false
			return 0
	_offset += width
	return value
