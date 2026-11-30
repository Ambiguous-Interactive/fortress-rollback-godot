extends "res://webrtc_game.gd"

# Measurement wraps the original callbacks. Clocks never affect simulation state.
const WARMUP_FRAMES: int = 8
var active: bool = false
var callback_us: int = 0
var callback_count: int = 0


func save_state(boundary: int, writer: RefCounted) -> Driver.SaveResult:
	var started: int = Time.get_ticks_usec() if active else 0
	var result: Driver.SaveResult = super.save_state(boundary, writer)
	if active:
		_record(started)
	return result


func load_state(boundary: int, reader: RefCounted) -> bool:
	var started: int = Time.get_ticks_usec() if active else 0
	var result: bool = super.load_state(boundary, reader)
	if active:
		_record(started)
	return result


func simulate_frame(input_frame: int, inputs: RefCounted) -> bool:
	var started: int = Time.get_ticks_usec() if active else 0
	var result: bool = super.simulate_frame(input_frame, inputs)
	if active:
		_record(started)
	return result


func _record(started: int) -> void:
	callback_us += Time.get_ticks_usec() - started
	callback_count += 1
