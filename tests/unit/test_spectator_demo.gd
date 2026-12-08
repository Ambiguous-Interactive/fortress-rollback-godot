extends RefCounted

# Value: protects=delayed viewer follows corrected original game; fails_when=predictions stream or spectator stalls host; why_new=playable host/export composition; seam=none
const Scene = preload("res://examples/spectator/spectator.gd")
const Spectator = preload("res://addons/fortress_rollback/core/spectator_session.gd")
const Demo = preload("res://examples/spectator/demo.gd")
const Game = preload("res://examples/integration/game.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const Player = preload("res://addons/fortress_rollback/core/replay_player.gd")


class RestartGame:
	extends Game
	var on_advance: Callable


	func simulate_frame(frame: int, inputs: Types.FrameInputs) -> bool:
		on_advance.call()
		return super.simulate_frame(frame, inputs)


class FailingViewerGame:
	extends Game
	var fail_kind: int = -1


	func save_state(frame: int, writer: Game.Writer) -> Demo.Driver.SaveResult:
		if fail_kind == Types.Kind.SAVE:
			return Demo.Driver.SaveResult.new(false)
		return super.save_state(frame, writer)


	func simulate_frame(frame: int, inputs: Types.FrameInputs) -> bool:
		if fail_kind == Types.Kind.ADVANCE:
			return false
		return super.simulate_frame(frame, inputs)


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"corrected_viewing",
			"pause_and_catchup",
			"catchup_speed",
			"catchup_control",
			"catchup_once",
			"catchup_once_control",
			"follow_live",
			"follow_live_controls",
			"lost_history",
			"idle_host_liveness",
			"clean_host_end",
			"paused_final_tail",
			"single_frame",
			"single_frame_end",
			"single_frame_control",
			"host_loss",
			"host_loss_control",
			"restart_lifetimes",
			"restart_busy",
			"service_busy",
			"playback_feedback",
			"terminal_feedback",
			"host_delay_controls",
			"host_pause",
			"readable_layout",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	if name == "readable_layout":
		_readable_layout(context)
	elif name == "host_pause":
		_host_pause(context)
	elif name == "host_delay_controls":
		_host_delay_controls(context)
	elif name == "corrected_viewing":
		_corrected_viewing(context)
	elif name == "pause_and_catchup":
		_pause_and_catchup(context)
	elif name in ["catchup_speed", "catchup_control", "catchup_once", "catchup_once_control", "follow_live", "follow_live_controls"]:
		call("_" + name, context)
	elif name == "lost_history":
		_lost_history(context)
	elif name == "paused_final_tail":
		_paused_final_tail(context)
	elif (
		name
		in [
			"single_frame",
			"single_frame_end",
			"single_frame_control",
			"host_loss",
			"host_loss_control",
			"restart_lifetimes",
			"restart_busy",
			"service_busy",
			"playback_feedback",
			"terminal_feedback",
		]
	):
		call("_" + name, context)
	elif name == "clean_host_end":
		_clean_host_end(context)
	else:
		_idle_host_liveness(context)
	context.finish()


func _corrected_viewing(context: RefCounted) -> void:
	_rejected_host_buttons(context)
	var demo: Demo = Demo.new()
	context.equal(demo.start(), Types.Code.OK, "start delayed viewer")
	var reference: Game = Game.new()
	var history: Array[PackedByteArray] = [reference.canonical_bytes()]
	for tick: int in range(260):
		var frame: int = demo.host.loop.session.status().current_frame
		var buttons: int = Game.RIGHT | (Game.FIRE if frame % 5 < 3 else Game.LEFT)
		var code: int = demo.tick(buttons)
		context.equal(code in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "host advances or waits")
		if demo.host.loop.session.status().current_frame > frame:
			var row: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(reference.simulate_frame(frame, Types.FrameInputs.new(row, statuses)), true, "independent actual inputs")
			history.append(reference.canonical_bytes())
		context.bytes_equal(demo.game.canonical_bytes(), history[demo.game.frame], demo.game.frame, "viewer equals original corrected prefix")
		context.equal(demo.viewer.status().current_frame <= maxi(0, demo.host.loop.session.status().confirmed_frame - 11), true, "delay boundary")
	context.equal(demo.host.load_count() > 0, true, "host actually corrected prediction")
	context.equal(demo.game.frame > 100, true, "viewer makes sustained progress past ring wrap")
	context.equal(demo.viewer.statistics().rollback_count, 0, "viewer never predicts")


func _pause_and_catchup(context: RefCounted) -> void:
	_viewing_delay(context)
	var demo: Demo = Demo.new()
	demo.start()
	for tick: int in range(80):
		demo.tick(0)
	demo.is_paused = true
	var paused: int = demo.game.frame
	for tick: int in range(30):
		demo.tick(Game.RIGHT)
	context.equal(demo.game.frame, paused, "viewer pause")
	context.equal(demo.host.loop.game.frame > paused + 25, true, "host unaffected by viewer pause")
	demo.is_paused = false
	for tick: int in range(30):
		var before: int = demo.game.frame
		demo.tick(0)
		context.equal(demo.game.frame - before <= 4, true, "bounded catchup")
	context.equal(demo.viewer.recommended_steps() <= 1, true, "viewer returns to delayed live edge")


func _lost_history(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	demo.start()
	demo.is_paused = true
	for tick: int in range(300):
		demo.tick(0)
	context.equal(demo.viewer_code, Types.Code.HISTORY_UNAVAILABLE, "long pause cannot invent missing initial history")
	context.equal(demo.viewer.status().lifecycle, Types.Lifecycle.TERMINATED, "viewer stops explicitly")
	var frame: int = demo.host.loop.game.frame
	context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "host continues after viewer failure")
	context.equal(demo.host.loop.game.frame, frame + 1, "no spectator effect on host")
	context.equal(demo.start(), Types.Code.OK, "explicit fresh game restart")
	context.equal(demo.game.frame, 0, "fresh viewer state")


# Value: protects=example forwards liveness without confirmed inputs; fails_when=startup idle sends no keepalive; why_new=normal ticks stay below timeout; seam=none
func _idle_host_liveness(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.start(), Types.Code.OK, "start host and viewer")
	context.equal(demo.tick(0), Types.Code.OK, "host begins predicting before remote input")
	context.equal(demo.next_host_frame, 0, "no confirmed row was delivered")
	context.equal(demo.stream.poll(10000000), Types.Code.OK, "host's rowless tick refreshed viewer liveness")
	context.equal(demo.viewer.status().reason, Types.Code.OK, "live idle host preserves viewer")


# Value: protects=playable final tail without a phantom host tick; fails_when=ending skips correction or paused tail; why_new=demo only runs indefinitely; seam=none
func _clean_host_end(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.has_method("finish_host"), true, "example exposes clean ending")
	if not demo.has_method("finish_host"):
		return
	for pause: bool in [false, true]:
		context.equal(demo.start(), Types.Code.OK, "fresh ending example")
		var reference: Game = Game.new()
		for tick: int in range(40):
			var frame: int = demo.host.loop.game.frame
			var buttons: int = Game.RIGHT | (Game.FIRE if frame % 5 < 3 else 0)
			context.equal(demo.tick(buttons), Types.Code.OK, "original host input")
			var rows: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(reference.simulate_frame(frame, Types.FrameInputs.new(rows, statuses)), true, "independent final history")
		var final_frame: int = demo.host.loop.game.frame
		context.equal(demo.host.loop.session.status().confirmed_frame < final_frame - 1, true, "ending begins with outstanding actual input")
		demo.is_paused = pause
		context.equal(demo.finish_host(), Types.Code.OK, "request final host boundary")
		context.equal(demo.finish_host(), Types.Code.OK, "repeated end request is idempotent")
		for tick: int in range(20):
			context.equal(demo.tick(Game.LEFT) in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "drain without new host samples")
		context.equal(demo.host.loop.game.frame, final_frame, "host never adds a phantom final frame")
		context.bytes_equal(demo.host.loop.game.canonical_bytes(), reference.canonical_bytes(), final_frame, "final host corrected to original inputs")
		if pause:
			context.equal(demo.game.frame < final_frame, true, "pause holds clean tail")
			demo.is_paused = false
		for tick: int in range(20):
			context.equal(demo.tick(Game.LEFT), Types.Code.OK, "viewer catches up after host stops")
		context.equal(demo.viewer.status().lifecycle, Types.Lifecycle.TERMINATED, "clean tail visibly completes")
		context.equal(demo.viewer_code, Types.Code.TERMINATED, "clean end reason")
		context.bytes_equal(demo.game.canonical_bytes(), reference.canonical_bytes(), final_frame, "viewer displays exact final canonical host state")
		context.equal(demo.start(), Types.Code.OK, "restart creates a fresh host and viewer")
		context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "fresh host accepts input after ending")
		context.equal(demo.host.loop.game.frame, 1, "new host advances normally")


# Value: protects=stopped host liveness while final rows wait; fails_when=freeze suppresses heartbeat before END acceptance; why_new=short pauses never fill ring; seam=none
func _paused_final_tail(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.start(), Types.Code.OK, "fresh paused viewer")
	demo.is_paused = true
	for tick: int in range(130):
		context.equal(demo.tick(0), Types.Code.OK, "host advances with full paused viewer ring")
	context.equal(demo.finish_host(), Types.Code.OK, "stop host before retained history is lost")
	for tick: int in range(620):
		context.equal(demo.tick(0) in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "final packets wait with live host")
	context.equal(demo.is_host_finished, true, "host boundary settled")
	context.equal(demo.viewer.status().lifecycle, Types.Lifecycle.RUNNING, "backpressured final tail survives original ten-second deadline")
	context.equal(demo.game.frame, 0, "long pause simulates no viewer input")
	demo.is_paused = false
	for tick: int in range(150):
		demo.tick(0)
	context.equal(demo.viewer_code, Types.Code.TERMINATED, "resumed final tail ends cleanly")
	context.bytes_equal(demo.game.canonical_bytes(), demo.host.loop.game.canonical_bytes(), 130, "full stopped-host history survives pause")


# Value: protects=paused single-frame inspection; fails_when=step runs catchup or advances host; why_new=pause tests only resume continuous playback; seam=none
func _single_frame(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.has_method("step_viewer"), true, "viewer exposes single-frame playback")
	if not demo.has_method("step_viewer"):
		return
	context.equal(demo.call("step_viewer"), Types.Code.NOT_CONFIGURED, "cannot step before startup")
	context.equal(demo.start(), Types.Code.OK, "start frame inspection")
	context.equal(demo.call("step_viewer"), Types.Code.PREDICTION_STALL, "empty viewer cannot invent inputs")
	context.equal(demo.is_paused, true, "single step pauses continuous playback")
	var reference: Game = Game.new()
	var history: Array[PackedByteArray] = [reference.canonical_bytes()]
	for tick: int in range(60):
		var frame: int = demo.host.loop.game.frame
		var buttons: int = Game.RIGHT | (Game.FIRE if frame % 5 < 3 else 0)
		context.equal(demo.tick(buttons), Types.Code.OK, "host advances while viewer remains paused")
		var rows: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
		var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
		context.equal(reference.simulate_frame(frame, Types.FrameInputs.new(rows, statuses)), true, "independent original-input history")
		history.append(reference.canonical_bytes())
	context.equal(demo.game.frame, 0, "host ticking does not resume paused viewer")
	var host_frame: int = demo.host.loop.game.frame
	var confirmed: int = demo.host.loop.session.status().confirmed_frame
	var playable: int = demo.viewer.host_frontier() - 11
	for frame: int in range(playable):
		context.equal(demo.call("step_viewer"), Types.Code.OK, "inspect exactly one confirmed frame")
		context.equal(demo.game.frame, frame + 1, "single step ignores multi-frame catchup advice")
		context.equal(demo.is_paused, true, "inspection preserves pause")
		context.bytes_equal(demo.game.canonical_bytes(), history[frame + 1], frame + 1, "inspected state matches original input prefix")
	context.equal(demo.call("step_viewer"), Types.Code.PREDICTION_STALL, "single step cannot bypass stream delay")
	context.equal(demo.game.frame, playable, "delay stall leaves game unchanged")
	context.equal(demo.host.loop.game.frame, host_frame, "inspection never advances host")
	context.equal(demo.host.loop.session.status().confirmed_frame, confirmed, "inspection never changes player confirmation")
	demo.is_paused = false
	context.equal(demo.tick(Game.LEFT), Types.Code.OK, "resume host and viewer")
	context.equal(demo.is_paused, false, "regular playback resumes explicitly")
	context.equal(demo.game.frame > playable, true, "resumed viewer follows new confirmed history")


# Value: protects=single-step final tail and failure diagnostics; fails_when=terminal action invents frame or erases failure; why_new=tail tests use continuous playback; seam=none
func _single_frame_end(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.has_method("step_viewer"), true, "viewer exposes single-frame playback")
	if not demo.has_method("step_viewer"):
		return
	for count: int in [0, 40]:
		context.equal(demo.start(), Types.Code.OK, "fresh ending inspection")
		demo.is_paused = true
		for tick: int in range(count):
			context.equal(demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "host input before ending")
		context.equal(demo.finish_host(), Types.Code.OK, "freeze host")
		for tick: int in range(20):
			context.equal(demo.tick(0) in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "confirm and publish final rows")
		for frame: int in range(count):
			context.equal(demo.call("step_viewer"), Types.Code.OK, "step through final tail")
			context.equal(demo.game.frame, frame + 1, "exact final-tail step")
		context.bytes_equal(demo.game.canonical_bytes(), demo.host.loop.game.canonical_bytes(), count, "inspected tail reaches exact final host state")
		context.equal(demo.call("step_viewer"), Types.Code.TERMINATED, "final control call reports clean completion")
		context.equal(demo.call("step_viewer"), Types.Code.TERMINATED, "repeated completion is stable")
		context.equal(demo.game.frame, count, "terminal step creates no phantom frame")
	context.equal(demo.start(), Types.Code.OK, "restart after single-step completion")
	demo.is_paused = true
	for tick: int in range(300):
		demo.tick(0)
	context.equal(demo.call("step_viewer"), Types.Code.HISTORY_UNAVAILABLE, "step preserves lost-history cause")
	context.equal(demo.viewer_code, Types.Code.HISTORY_UNAVAILABLE, "failure remains visible")
	context.equal(demo.start(), Types.Code.OK, "restart after failed inspection")
	context.equal(demo.is_paused, false, "restart restores continuous playback")


# Value: protects=scene keyboard frame-step control; fails_when=N is unbound or repeats on held key; why_new=demo API tests bypass scene input; seam=none
func _single_frame_control(context: RefCounted) -> void:
	_pointer_playback_controls(context)
	_pause_control_ownership(context)
	var scene: Node2D = Scene.new()
	scene._ready()
	for tick: int in range(50):
		scene.demo.tick(Game.RIGHT)
	var key: InputEventKey = InputEventKey.new()
	key.keycode = KEY_P
	key.pressed = true
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, true, "existing pause control prepares inspection")
	for tick: int in range(10):
		scene.demo.tick(Game.RIGHT)
	var frame: int = scene.demo.game.frame
	key.keycode = KEY_N
	key.pressed = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.game.frame, frame, "key release never advances viewer")
	key.pressed = true
	key.echo = true
	scene._unhandled_key_input(key)
	context.equal(scene.demo.game.frame, frame, "held key never repeats viewer advance")
	key.echo = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, true, "N key enters paused inspection")
	context.equal(scene.demo.game.frame, frame + 1, "N key advances one eligible frame")
	context.equal(scene._label.text.contains("N: step viewer"), true, "help exposes frame-step key")
	key.keycode = KEY_P
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, false, "P resumes playback after inspection")
	var host_frame: int = scene.demo.host.loop.game.frame
	frame = scene.demo.game.frame
	key.keycode = KEY_U
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[0], 13, "unshifted U raises delay without layout punctuation")
	key.keycode = KEY_Y
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[0], 12, "unshifted Y lowers delay without layout punctuation")
	key.keycode = KEY_BRACKETRIGHT
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[0], 13, "right bracket raises cushion one confirmed frame")
	context.equal(scene._label.text.contains("Viewer holds 13 confirmed frames"), true, "delay feedback reflects selected policy")
	context.equal(scene._label.text.contains("Y / [: less delay | U / ]: more delay"), true, "help exposes delay controls")
	key.keycode = KEY_BRACKETLEFT
	for press: int in range(15):
		scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[0], 0, "left bracket reaches zero without going negative")
	context.equal(scene.demo.game.frame, frame, "delay keys never step viewer")
	context.equal(scene.demo.host.loop.game.frame, host_frame, "delay keys never step host")
	context.equal(scene.demo.is_paused, false, "delay keys preserve continuous viewing")
	key.keycode = KEY_BRACKETRIGHT
	for press: int in range(140):
		scene._unhandled_key_input(key)
	var maximum_delay: int = Demo.Config.new().queue_capacity - 1
	context.equal(scene.demo.viewer.playback_policy()[0], maximum_delay, "delay key cannot exceed retained ring")
	context.equal(scene._label.text.contains("Viewer holds %d confirmed frames" % maximum_delay), true, "upper-bound display retains accepted delay")
	scene.demo.lose_host_connection()
	key.keycode = KEY_BRACKETLEFT
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[0], maximum_delay, "terminal delay key leaves policy unchanged")
	context.equal(scene._label.text.contains("HOST CONNECTION LOST"), true, "terminal refusal preserves visible cause")
	scene.free()


# Value: protects=known host loss stops buffered viewing while host remains playable;
# fails_when=disconnect drains stale input or blocks restart; why_new=demo covers clean end only; seam=none
func _host_loss(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.has_method("lose_host_connection"), true, "example exposes unexpected host loss")
	if not demo.has_method("lose_host_connection"):
		return
	context.equal(demo.call("lose_host_connection"), Types.Code.NOT_CONFIGURED, "no host connection before startup")
	for pause: bool in [false, true]:
		context.equal(demo.start(), Types.Code.OK, "start host-loss scenario")
		for tick: int in range(40):
			context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "play before host loss")
		demo.is_paused = pause
		for tick: int in range(10):
			context.equal(demo.tick(Game.LEFT), Types.Code.OK, "retain host rows before loss")
		context.equal(demo.viewer.host_frontier() >= demo.game.frame, true, "loss occurs with buffered confirmed input")
		var frame: int = demo.game.frame
		var canonical: PackedByteArray = demo.game.canonical_bytes()
		var host_frame: int = demo.host.loop.game.frame
		demo.viewer.drain_events()
		context.equal(demo.call("lose_host_connection"), Types.Code.PROTOCOL_FAILED, "known loss terminates playback immediately")
		context.equal(demo.viewer.status().lifecycle, Types.Lifecycle.TERMINATED, "host loss is terminal")
		context.equal(demo.viewer.status().reason, Types.Code.PROTOCOL_FAILED, "loss cause remains visible")
		context.equal(demo.viewer_code, Types.Code.PROTOCOL_FAILED, "demo retains loss cause")
		context.equal(demo.call("lose_host_connection"), Types.Code.PROTOCOL_FAILED, "repeated loss retains first cause")
		var events: Array[RefCounted] = demo.viewer.drain_events()
		context.equal(events.size(), 1, "host loss publishes one terminal event")
		if events.size() == 1:
			context.equal(events[0].kind, Demo.Spectator.EventKind.TERMINATED, "host loss lifecycle event")
			context.equal(events[0].frame, frame, "loss identifies stopped viewer boundary")
			context.equal(events[0].reason, Types.Code.PROTOCOL_FAILED, "event carries loss reason")
		context.equal(demo.step_viewer(), Types.Code.PROTOCOL_FAILED, "inspection cannot consume buffered rows after loss")
		demo.is_paused = false
		for tick: int in range(15):
			context.equal(demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "host continues without its viewer")
		context.equal(demo.host.loop.game.frame, host_frame + 15, "viewer loss never stalls the host")
		context.equal(demo.game.frame, frame, "no buffered row advances after loss")
		context.bytes_equal(demo.game.canonical_bytes(), canonical, frame, "host loss preserves last displayed state")
		context.equal(demo.viewer.drain_events().is_empty(), true, "later service does not duplicate termination")
		context.equal(demo.start(), Types.Code.OK, "restart after unexpected loss")
		context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "fresh host and viewer are usable")
		context.equal(demo.viewer.status().reason, Types.Code.OK, "restart clears prior failure")
	context.equal(demo.start(), Types.Code.OK, "empty clean ending control")
	context.equal(demo.finish_host(), Types.Code.OK, "request clean ending")
	context.equal(demo.tick(0), Types.Code.OK, "complete empty host")
	context.equal(demo.viewer_code, Types.Code.TERMINATED, "control completes cleanly")
	context.equal(demo.call("lose_host_connection"), Types.Code.TERMINATED, "later disconnect preserves clean first cause")
	context.equal(demo.viewer_code, Types.Code.TERMINATED, "clean completion remains visible")
	context.equal(demo.start(), Types.Code.OK, "external terminal control")
	demo.viewer.terminate(Types.Code.HISTORY_UNAVAILABLE)
	context.equal(demo.call("lose_host_connection"), Types.Code.HISTORY_UNAVAILABLE, "external first cause takes precedence")
	context.equal(demo.viewer_code, Types.Code.HISTORY_UNAVAILABLE, "synchronize displayed external cause")
	context.equal(demo.is_host_connection_lost, false, "later disconnect does not relabel an earlier failure")


# Value: protects=playable host-loss and restart controls; fails_when=L is unbound or held repeats;
# why_new=API tests bypass keyboard dispatch; seam=none
func _host_loss_control(context: RefCounted) -> void:
	_modified_shortcuts(context)
	_pointer_host_controls(context)
	_pointer_host_loss(context)
	var scene: Node2D = Scene.new()
	scene._ready()
	for tick: int in range(40):
		scene.demo.tick(Game.RIGHT)
	var key: InputEventKey = InputEventKey.new()
	key.keycode = KEY_L
	key.pressed = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.status().lifecycle, Types.Lifecycle.RUNNING, "release does not disconnect")
	key.pressed = true
	key.echo = true
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.status().lifecycle, Types.Lifecycle.RUNNING, "held key does not disconnect")
	key.echo = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.status().reason, Types.Code.PROTOCOL_FAILED, "L reports host connection loss")
	context.equal(scene._label.text.contains("HOST CONNECTION LOST"), true, "loss has a readable explanation")
	context.equal(scene._label.text.contains("L: lose host link"), true, "help exposes loss control")
	key.keycode = KEY_R
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.status().lifecycle, Types.Lifecycle.RUNNING, "R starts a fresh viewer")
	context.equal(scene.demo.viewer_code, Types.Code.OK, "restart clears displayed failure")
	scene.free()


# Value: protects=pointer host loss immediately stops retained playback; fails_when=button is absent or waits for an active request;
# why_new=host loss keyboard coverage omits pointer dispatch and held requests; seam=scene controls
func _pointer_host_loss(context: RefCounted) -> void:
	for owned_request: bool in [false, true]:
		var scene: Node2D = Scene.new()
		scene._ready()
		var button: Button = scene.get_node_or_null("SpectatorControls/Content/HostControls/LoseHostLink")
		context.equal(button != null, true, "pointer users can simulate host-link loss")
		if button == null:
			scene.free()
			continue
		context.equal(button.focus_mode, Control.FOCUS_NONE, "loss control preserves host keyboard focus")
		scene.demo.set_paused(owned_request)
		for tick: int in range(40):
			context.equal(scene.demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "host supplies buffered original rows")
		var opened: Types.Result
		if owned_request:
			opened = scene.demo.viewer.begin_advance()
			context.equal(opened.code, Types.Code.READY, "viewer retains an unfinished expert request")
		scene._update_label()
		context.equal(button.disabled, false, "known link loss remains available during active playback")
		var frame: int = scene.demo.game.frame
		var displayed: PackedByteArray = scene.demo.game.canonical_bytes()
		var host_frame: int = scene.demo.host.loop.game.frame
		button.pressed.emit()
		context.equal(button.disabled, true, "stopped viewer disables repeated link loss")
		context.equal(scene.demo.viewer.status().reason, Types.Code.PROTOCOL_FAILED, "pointer reports actual host-loss cause")
		context.equal(scene._label.text.contains("HOST CONNECTION LOST"), true, "pointer loss explains viewer stop")
		if owned_request:
			context.equal(opened.batch.next_request(), null, "known loss expires unfinished playback")
		button.pressed.emit()
		context.equal(scene.demo.tick(Game.LEFT), Types.Code.OK, "player host continues after viewer loss")
		context.equal(scene.demo.host.loop.game.frame, host_frame + 1, "pointer loss does not stop host simulation")
		context.bytes_equal(scene.demo.game.canonical_bytes(), displayed, frame, "pointer loss preserves last displayed original state")
		scene._restart()
		context.equal(button.disabled, false, "fresh viewer restores link-loss control")
		scene.demo.finish_host()
		scene.demo.tick(0)
		scene._update_label()
		context.equal(scene.demo.viewer.is_complete(), true, "empty host control ends cleanly")
		context.equal(button.disabled, true, "clean completion disables misleading link loss")
		button.pressed.emit()
		context.equal(scene.demo.viewer.is_complete(), true, "direct signal preserves clean first cause")
		context.equal(scene.demo.is_host_connection_lost, false, "clean playback is never relabeled as connection loss")
		scene.free()


# Value: protects=modified application shortcuts preserve the spectator match; fails_when=Ctrl+R restarts or Ctrl+P pauses;
# why_new=ordinary shortcut tests omit modifier combinations; seam=scene input
func _modified_shortcuts(context: RefCounted) -> void:
	var shortcuts: PackedInt32Array = PackedInt32Array(
		[KEY_P, KEY_N, KEY_C, KEY_F, KEY_BRACKETLEFT, KEY_BRACKETRIGHT, KEY_COMMA, KEY_PERIOD, KEY_Y, KEY_U, KEY_I, KEY_O, KEY_L, KEY_E, KEY_V, KEY_R]
	)
	for modifier: String in ["alt_pressed", "ctrl_pressed", "meta_pressed", "shift_pressed"]:
		var scene: Node2D = Scene.new()
		scene._ready()
		for tick: int in range(40):
			scene.demo.tick(Game.RIGHT | Game.FIRE)
		var host: RefCounted = scene.demo.host
		var viewer: RefCounted = scene.demo.viewer
		var before: Array = _service_observation(scene.demo)
		var host_bytes: PackedByteArray = scene.demo.host.loop.game.canonical_bytes()
		var viewer_bytes: PackedByteArray = scene.demo.game.canonical_bytes()
		for shortcut: int in shortcuts:
			var key: InputEventKey = InputEventKey.new()
			key.keycode = shortcut
			key.pressed = true
			key.set(modifier, true)
			scene._unhandled_key_input(key)
			context.equal(_service_observation(scene.demo), before, "modified shortcuts preserve service and playback policy")
			context.equal(scene.demo.host == host and scene.demo.viewer == viewer, true, "modified shortcuts preserve the owned match")
			context.equal(scene.demo.is_host_connection_lost, false, "modified shortcut cannot disconnect the host")
			context.equal(scene._replay_notice, "", "modified shortcut cannot request a replay export")
			context.bytes_equal(scene.demo.host.loop.game.canonical_bytes(), host_bytes, 40, "modified shortcuts preserve host state")
			context.bytes_equal(scene.demo.game.canonical_bytes(), viewer_bytes, scene.demo.game.frame, "modified shortcuts preserve displayed state")
		scene.free()


# Value: protects=pointer users can finish and restart with owned match retirement; fails_when=buttons bypass requests or retain prior playback;
# why_new=restart and end controls require keyboard input; seam=scene controls
func _pointer_host_controls(context: RefCounted) -> void:
	for ending: String in ["clean", "loss"]:
		var scene: Node2D = Scene.new()
		scene._ready()
		var end_button: Button = scene.get_node_or_null("SpectatorControls/Content/HostControls/EndHost")
		var restart_button: Button = scene.get_node_or_null("SpectatorControls/Content/HostControls/RestartMatch")
		context.equal(end_button != null and restart_button != null, true, "pointer users can finish and restart the match")
		if end_button == null or restart_button == null:
			scene.free()
			continue
		context.equal(end_button.focus_mode, Control.FOCUS_NONE, "end control preserves host keyboard focus")
		context.equal(restart_button.focus_mode, Control.FOCUS_NONE, "restart control preserves host keyboard focus")
		context.equal(end_button.disabled or restart_button.disabled, false, "fresh match permits host actions")
		scene.demo.set_paused(true)
		for tick: int in range(40):
			context.equal(scene.demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "host supplies original history")
		var old_host: RefCounted = scene.demo.host
		var old_viewer: RefCounted = scene.demo.viewer
		var old_driver: RefCounted = scene.demo.driver
		var old_game: Game = scene.demo.game
		var opened: Types.Result = old_viewer.begin_advance()
		context.equal(opened.code, Types.Code.READY, "viewer expert request owns the match")
		scene._update_label()
		context.equal(end_button.disabled and restart_button.disabled, true, "active request disables both host controls")
		var before: Array = _service_observation(scene.demo)
		scene._replay_notice = "Saved replay is still available."
		end_button.pressed.emit()
		restart_button.pressed.emit()
		context.equal(_service_observation(scene.demo), before, "direct host signals preserve active request ownership")
		context.equal(scene.demo.is_finishing, false, "owned request cannot queue host completion")
		context.equal(scene._replay_notice, "Saved replay is still available.", "refused restart preserves replay notice")
		context.equal(scene.demo.host == old_host and scene.demo.viewer == old_viewer, true, "refused restart retains match identity")
		var request: Types.Request = opened.batch.next_request()
		while request != null:
			var checksum: PackedByteArray = PackedByteArray()
			var accepted: bool
			if request.kind == Types.Kind.SAVE:
				var saved: Demo.Driver.SaveResult = old_game.save_state(request.frame, request.writer)
				accepted = saved.ok
				checksum = saved.checksum
			else:
				accepted = old_game.simulate_frame(request.frame, request.inputs)
			context.equal(old_viewer.complete_request(request.batch_id, request.request_id, accepted, checksum).code, Types.Code.OK, "complete owned original playback request")
			request = opened.batch.next_request()
		if ending == "clean":
			end_button.pressed.emit()
			context.equal(scene.demo.is_finishing, true, "pointer queues clean host completion")
			context.equal(end_button.disabled, true, "queued ending disables repeated end control")
			for tick: int in range(20):
				scene.demo.tick(0)
			context.equal(scene.demo.is_host_finished, true, "host corrects and closes complete original history")
			context.equal(scene.demo.game.frame, 1, "clean ending preserves paused viewing")
			context.equal(scene.demo.catch_up_viewer(), Types.Code.TERMINATED, "viewer drains full clean tail")
			context.bytes_equal(scene.demo.game.canonical_bytes(), old_host.loop.game.canonical_bytes(), 40, "pointer ending retains canonical original state")
		else:
			scene.demo.lose_host_connection()
		scene._update_label()
		context.equal(restart_button.disabled, false, "stopped viewer retains pointer recovery")
		var old_bytes: PackedByteArray = scene.demo.game.canonical_bytes()
		restart_button.pressed.emit()
		context.equal(scene.demo.host != old_host and scene.demo.viewer != old_viewer, true, "pointer recovery starts fresh match identities")
		context.equal(scene.demo.game.frame, 0, "pointer recovery starts at original state")
		context.equal(scene.demo.viewer.status().reason, Types.Code.OK, "fresh viewer clears prior termination")
		context.equal(scene._replay_notice, "", "successful replacement clears old replay notice")
		context.equal(end_button.disabled or restart_button.disabled, false, "replacement restores host controls")
		var samples: Array[Demo.Driver.LocalInput] = []
		context.equal(old_driver.step(100 * Demo.Host.TICK_US, samples).code, Types.Code.TERMINATED, "retained old driver cannot resume")
		context.equal(old_host.loop.session.status().reason, Types.Code.TERMINATED, "restart retires original host")
		context.bytes_equal(old_game.canonical_bytes(), old_bytes, old_viewer.status().current_frame, "restart freezes retained old viewer game")
		context.equal(scene.demo.tick(Game.LEFT), Types.Code.OK, "replacement match accepts new host input")
		scene.free()


# Value: protects=restart retires retained match handles; fails_when=old drivers consume buffered rows;
# why_new=keyboard restart checks only the replacement viewer; seam=none
func _restart_lifetimes(context: RefCounted) -> void:
	_scene_exit(context)
	for scenario: String in ["control", "restart", "failed"]:
		var demo: Demo = Demo.new()
		context.equal(demo.start(), Types.Code.OK, "start retained-handle scenario")
		demo.is_paused = true
		for tick: int in range(35):
			context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "buffer old confirmed rows")
		context.equal(demo.host.start_replay(), Types.Code.OK, "retain host's public replay capability")
		var old_replay: RefCounted = demo.host.replay_player
		var old_host: RefCounted = demo.host
		var old_viewer: RefCounted = demo.viewer
		var old_driver: RefCounted = demo.driver
		var old_stream: RefCounted = demo.stream
		var old_game: Game = demo.game
		context.equal(old_viewer.recommended_steps() > 0, true, "retained old viewer can consume history")
		if scenario == "failed":
			old_viewer.terminate(Types.Code.PROTOCOL_FAILED)
		if scenario != "control":
			context.equal(demo.start(), Types.Code.OK, "replace match after buffering")
			context.equal(old_host.loop.session.status().reason, Types.Code.TERMINATED, "old player match is retired")
			context.equal(old_viewer.status().reason, Types.Code.PROTOCOL_FAILED if scenario == "failed" else Types.Code.TERMINATED, "viewer retirement preserves first cause")
		var frame: int = old_game.frame
		var bytes: PackedByteArray = old_game.canonical_bytes()
		var samples: Array[Demo.Driver.LocalInput] = []
		context.equal(
			old_driver.step(35 * Demo.Host.TICK_US, samples).code,
			Types.Code.OK if scenario == "control" else Types.Code.TERMINATED,
			"old driver cannot consume history after replacement",
		)
		context.equal(old_replay.step(), Types.Code.OK if scenario == "control" else Types.Code.TERMINATED, "host replay retires with its match")
		context.equal(old_stream.poll(35 * Demo.Host.TICK_US), Types.Code.OK if scenario == "control" else Types.Code.TERMINATED, "old stream cannot service retired playback")
		if scenario != "control":
			context.bytes_equal(old_game.canonical_bytes(), bytes, frame, "retained retired game stays frozen")
			context.equal(demo.tick(Game.LEFT), Types.Code.OK, "new host remains playable")
			context.equal(demo.viewer.status().reason, Types.Code.OK, "new viewer remains live")


# Value: protects=restart preserves active callback ownership; fails_when=old completion replaces the match;
# why_new=restart controls run between completed steps; seam=none
func _restart_busy(context: RefCounted) -> void:
	for actor: String in ["host", "viewer", "batch", "game_callback", "host_replay_batch", "stopped_host_replay_callback"]:
		var demo: Demo = Demo.new()
		context.equal(demo.start(), Types.Code.OK, "start guarded restart scenario")
		demo.is_paused = true
		for tick: int in range(35):
			demo.tick(Game.RIGHT)
		var host: RefCounted = demo.host
		var viewer: RefCounted = demo.viewer
		var attempts: PackedInt32Array = PackedInt32Array()
		var restart: Callable = func(_code: int, _before: int, _after: int) -> void:
			attempts.append(demo.start())
			context.equal(demo.host == host and demo.viewer == viewer, true, "busy restart preserves match identity")
		if actor == "stopped_host_replay_callback":
			context.equal(host.start_replay(), Types.Code.OK, "start cancellable host replay")
			var player: RefCounted = host.replay_player
			var game: RestartGame = RestartGame.new()
			var owner: WeakRef = weakref(demo)
			game.on_advance = func() -> void:
				var target: RefCounted = owner.get_ref()
				target.host.stop_replay()
				target.host.stop_replay()
				context.equal(target.host.replay_player, null, "callback cancellation exits host replay mode")
				attempts.append(target.start())
				context.equal(target.host == host and target.viewer == viewer, true, "stopped replay callback preserves spectator match identity")
			context.equal(player.configure(host.loop.session.replay(), game, Game.SNAPSHOT_BYTES), Types.Code.OK, "configure callback host replay")
			context.equal(player.step(), Types.Code.TERMINATED, "host replay cancellation preserves first cause")
			game.on_advance = Callable()
			context.equal(attempts, PackedInt32Array([Types.Code.BUSY]), "stopped host replay callback blocks spectator replacement")
		elif actor == "host_replay_batch":
			context.equal(host.start_replay(), Types.Code.OK, "start public host replay")
			context.equal(host.replay_player.begin_advance().code, Types.Code.READY, "open host replay expert batch")
			context.equal(demo.start(), Types.Code.BUSY, "host replay batch blocks spectator match replacement")
			context.equal(demo.host == host and demo.viewer == viewer, true, "host replay batch preserves match identity")
			host.stop_replay()
		elif actor == "game_callback":
			var owner: WeakRef = weakref(demo)
			var game: RestartGame = RestartGame.new()
			game.on_advance = func() -> void:
				var target: RefCounted = owner.get_ref()
				context.equal(target.start(), Types.Code.BUSY, "active game callback blocks replacement")
				context.equal(target.host == host and target.viewer == viewer, true, "game callback preserves match identity")
			demo.game = game
			demo.driver = Demo.Driver.new(viewer, game)
			context.equal(demo.step_viewer(), Types.Code.OK, "original game callback completes")
			game.on_advance = Callable()
		elif actor == "batch":
			var advance: Types.Result = viewer.begin_advance()
			context.equal(advance.code, Types.Code.READY, "open real expert batch")
			context.equal(demo.start(), Types.Code.BUSY, "active batch blocks match replacement")
			context.equal(demo.host == host and demo.viewer == viewer, true, "active batch preserves match identity")
			viewer.terminate()
		else:
			var driver: RefCounted = host.loop.driver if actor == "host" else demo.driver
			driver.step_completed.connect(restart)
			if actor == "host":
				context.equal(demo.tick(Game.LEFT), Types.Code.OK, "host completes guarded step")
			else:
				context.equal(demo.step_viewer(), Types.Code.OK, "viewer completes guarded step")
			driver.step_completed.disconnect(restart)
			context.equal(attempts, PackedInt32Array([Types.Code.BUSY]), "completion callback cannot replace its match")
		context.equal(demo.start(), Types.Code.OK, "replacement works after ownership releases")


# Value: protects=active callbacks and expert batches own spectator service; fails_when=recursive controls consume time or stop viewing;
# why_new=restart guards do not cover playback and service actions; seam=none
func _service_busy(context: RefCounted) -> void:
	_scene_busy_retry(context)
	_host_replay_tick_ownership(context)
	for actor: String in ["host", "viewer", "batch", "game_callback"]:
		for action: String in ["tick", "step_viewer", "catch_up_viewer", "finish_host", "set_viewing_delay", "set_catchup_speed", "follow_live", "set_paused", "set_host_paused"]:
			var demo: Demo = Demo.new()
			context.equal(demo.start(), Types.Code.OK, "start guarded service")
			demo.is_paused = true
			for tick: int in range(35):
				demo.tick(Game.RIGHT)
			var owner: WeakRef = weakref(demo)
			var attempts: PackedInt32Array = PackedInt32Array()
			var attempt: Callable = func(_code: int = 0, _before: int = 0, _after: int = 0) -> void:
				var target: RefCounted = owner.get_ref()
				var before: Array = _service_observation(target)
				var host_paused_before: bool = target.is_host_paused
				var code: int
				if action in ["set_paused", "set_host_paused"]:
					code = target.call(action, false)
				elif action in ["set_viewing_delay", "set_catchup_speed"]:
					if not target.has_method(action):
						context.equal(false, true, "viewing delay exposes guarded adjustment")
						return
					code = target.call(action, 1)
				else:
					code = target.tick(Game.LEFT) if action == "tick" else target.call(action)
				attempts.append(code)
				context.equal(code, Types.Code.BUSY, "active " + actor + " refuses " + action)
				context.equal(_service_observation(target), before, "refused service preserves clocks, playback and host state")
				context.equal(target.is_host_paused, host_paused_before, "refused service preserves host pause")
			if actor == "batch":
				context.equal(demo.viewer.begin_advance().code, Types.Code.READY, "retain ordinary viewer expert batch")
				attempt.call()
				demo.viewer.terminate()
			elif actor == "game_callback":
				var callback_game: RestartGame = RestartGame.new()
				callback_game.on_advance = attempt
				demo.game = callback_game
				demo.driver = Demo.Driver.new(demo.viewer, callback_game)
				context.equal(demo.step_viewer(), Types.Code.OK, "viewer callback completes after guarded adjustment")
				callback_game.on_advance = Callable()
			else:
				var driver: RefCounted = demo.host.loop.driver if actor == "host" else demo.driver
				driver.step_completed.connect(attempt)
				context.equal(demo.tick(Game.RIGHT) if actor == "host" else demo.step_viewer(), Types.Code.OK, "outer service completes")
				driver.step_completed.disconnect(attempt)
				context.equal(demo.viewer.status().reason, Types.Code.OK, "refusal does not terminate viewing")
				context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "service resumes after completion handler")
			context.equal(attempts.size(), 1, "one guarded service attempt")


func _service_observation(demo: RefCounted) -> Array:
	return [
		demo._tick_count,
		demo.host.tick_count,
		demo.host.pending_input_count(),
		demo.host.loop.game.frame,
		demo.game.frame,
		demo.next_host_frame,
		demo.viewer_code,
		demo.is_paused,
		demo.is_finishing,
		demo.viewer.status().reason,
		demo.viewer.playback_policy(),
	]


# Value: protects=viewer explains buffering, paused final tail and lost history; fails_when=idle viewing claims active playback;
# why_new=demo lifecycle tests inspect codes without user guidance; seam=scene labels
func _playback_feedback(context: RefCounted) -> void:
	_gap_feedback(context)
	_buffer_pressure_feedback(context)
	var scene: Node2D = Scene.new()
	scene._ready()
	context.equal(scene._label.text.contains("BUFFERING"), true, "startup explains why viewer has not advanced")
	context.equal(scene._label.text.contains("confirmed input"), true, "startup identifies the input wait")
	for tick: int in range(60):
		scene.demo.tick(Game.RIGHT)
	scene._update_label()
	context.equal(scene.demo.game.frame > 0, true, "control reaches actual viewing")
	context.equal(scene._label.text.contains("WATCHING"), true, "eligible live input shows normal watching")
	context.equal(scene.demo.viewer.playback_status().state, Spectator.PlaybackState.DELAYED, "unpaused viewer retains deliberate delay")
	context.equal(scene.demo.viewer.playback_status().buffered_frames, 12, "the ordinary viewing policy holds twelve confirmed rows")
	context.equal(
		scene._label.text.get_slice("\n", 0),
		"Delayed spectator | WATCHING | viewing delay (12 confirmed frames buffered)",
		"delayed feedback names its reason and exact buffered count",
	)
	context.equal(scene.demo.viewer.set_playback(0, 4, 4), Types.Code.OK, "release viewing delay for input-gap observation")
	while scene.demo.viewer.recommended_steps() > 0:
		context.equal(scene.demo.step_viewer(), Types.Code.OK, "consume existing contiguous host prefix")
	scene.demo.is_paused = false
	scene._update_label()
	context.equal(scene._label.text.contains("BUFFERING"), true, "mid-match host gap must not claim active watching")
	context.equal(scene._label.text.contains("confirmed input"), true, "mid-match wait identifies missing host input")
	context.equal(scene.demo.viewer.set_playback(12, 4, 4), Types.Code.OK, "restore ordinary viewing policy")
	scene.demo.is_paused = true
	for tick: int in range(20):
		scene.demo.tick(Game.LEFT)
	scene._update_label()
	context.equal(scene._label.text.contains("PAUSED"), true, "ordinary pause stays visible")
	context.equal(
		scene._label.text.contains("Buffered %d confirmed frames | Later rows 0" % scene.demo.viewer.playback_status().buffered_frames),
		true,
		"paused backlog remains visible as host continues",
	)
	context.equal(scene.demo.finish_host(), Types.Code.OK, "stop host while viewer is paused")
	for tick: int in range(20):
		scene.demo.tick(0)
	scene._update_label()
	context.equal(scene.demo.is_host_finished, true, "host has published clean ending")
	context.equal(scene._label.text.contains("FINAL TAIL PAUSED"), true, "paused tail does not claim to drain")
	context.equal(scene._label.text.contains("P: resume or N: step"), true, "paused final tail gives recovery controls")
	scene.demo.is_paused = false
	scene.demo.tick(0)
	scene._update_label()
	context.equal(scene._label.text.contains("DRAINING FINAL TAIL"), true, "resumed tail shows actual draining")
	for tick: int in range(40):
		scene.demo.tick(0)
	scene._update_label()
	context.equal(scene._label.text.contains("COMPLETE"), true, "clean ending takes precedence over draining")
	context.equal(scene.demo.start(), Types.Code.OK, "fresh lost-history scenario")
	scene.demo.is_paused = true
	for tick: int in range(300):
		scene.demo.tick(0)
	scene._update_label()
	context.equal(scene.demo.viewer_code, Types.Code.HISTORY_UNAVAILABLE, "long pause actually loses bounded host history")
	context.equal(scene._label.text.contains("HISTORY UNAVAILABLE"), true, "lost history has a readable reason")
	context.equal(scene._label.text.contains("R: start again"), true, "lost history explains how to recover")
	scene.free()


# Value: protects=failed viewers retain their first cause in controls and labels; fails_when=generic stop reports COMPLETE;
# why_new=existing loss cases terminate through the demo itself; seam=none
func _terminal_feedback(context: RefCounted) -> void:
	_failure_feedback(context)
	for actor: String in ["external", "completion", "host", "clean", "cancel", "cancel_tail", "cancel_boundary"]:
		for service: String in ["tick", "step"]:
			var scene: Node2D = Scene.new()
			scene._ready()
			for tick: int in range(40):
				scene.demo.tick(Game.RIGHT)
			scene.demo.is_paused = true
			context.equal(scene.demo.viewer.is_complete(), false, "buffered viewer has not completed")
			var expected: int = Types.Code.TERMINATED if actor in ["clean", "cancel", "cancel_tail", "cancel_boundary"] else Types.Code.HISTORY_UNAVAILABLE
			if actor in ["clean", "cancel_tail", "cancel_boundary"]:
				context.equal(scene.demo.finish_host(), Types.Code.OK, "clean input ending")
				for tick: int in 30:
					scene.demo.tick(0)
				if actor == "cancel_boundary":
					for tick: int in 40:
						if scene.demo.game.frame == scene.demo.next_host_frame:
							break
						scene.demo.step_viewer()
					context.equal(scene.demo.game.frame, scene.demo.next_host_frame, "cancellation at exact clean final input boundary")
					context.equal(scene.demo.viewer.status().reason, Types.Code.OK, "ordinary terminal notification remains unserviced")
				if actor == "clean":
					scene.demo.is_paused = false
					for tick: int in 30:
						scene.demo.tick(0)
					scene.demo.is_paused = true
			if actor == "completion":
				var viewer: WeakRef = weakref(scene.demo.viewer)
				scene.demo.driver.step_completed.connect(
					func(_code: int, _before: int, _after: int) -> void:
						viewer.get_ref().terminate(expected),
					CONNECT_ONE_SHOT,
				)
			else:
				scene.demo.viewer.terminate(expected)
				scene._update_label()
				context.equal(scene._label.text.contains("COMPLETE"), actor == "clean", "label reads committed cause before another service")
			if actor == "host":
				scene.demo.host.loop.session.terminate(Types.Code.CALLBACK_FAILED)
			if service == "tick":
				scene.demo.is_paused = false
				scene.demo.tick(Game.LEFT)
			else:
				scene.demo.step_viewer()
			var frame: int = scene.demo.game.frame
			var canonical: PackedByteArray = scene.demo.game.canonical_bytes()
			context.equal(scene.demo.viewer_code, expected, "service reports committed first cause")
			context.equal(scene.demo.viewer.status().reason, expected, "service cannot replace first cause")
			context.equal(scene.demo.viewer.is_complete(), actor == "clean", "ordinary clean end alone completes playback")
			context.equal(scene.demo.step_viewer(), expected, "inspection preserves committed cause")
			scene.demo.tick(Game.LEFT)
			scene._update_label()
			context.equal(scene.demo.viewer_code, expected, "later host service cannot overwrite viewer cause")
			context.equal(scene._label.text.contains("COMPLETE"), actor == "clean", "only clean termination displays completion")
			context.equal(scene._label.text.contains("HISTORY UNAVAILABLE"), expected == Types.Code.HISTORY_UNAVAILABLE, "failure displays its specific cause")
			context.equal(scene.demo.game.frame, frame, "later service consumes no buffered frame")
			context.bytes_equal(scene.demo.game.canonical_bytes(), canonical, frame, "stopped viewer preserves displayed state")
			context.equal(scene.demo.start(), Types.Code.OK, "restart clears failed lifetime")
			context.equal(scene.demo.viewer_code, Types.Code.OK, "new viewer reports a fresh lifetime")
			scene.free()


# Value: protects=visible input-gap recovery guidance; fails_when=later received rows look like an idle host;
# why_new=ordinary demo publisher delivers rows in order; seam=public authenticated stream and scene label
func _gap_feedback(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	context.equal(scene.demo.viewer.set_playback(0, 4, 4), Types.Code.OK, "release intentional delay for gap feedback")
	var row: Array[PackedByteArray] = [PackedByteArray([0]), PackedByteArray([0])]
	for frame: int in [1, 3]:
		context.equal(scene.demo.stream.receive_packet(scene.demo.stream.encode_row(frame, row), 0), Types.Code.OK, "accept authenticated reordered input")
	scene.demo.is_paused = false
	scene._update_label()
	context.equal(
		scene._label.text.get_slice("\n", 0),
		"Delayed spectator | BUFFERING | waiting for confirmed frame 0 (2 later frames received)",
		"gap feedback names the exact missing frame and retained later rows",
	)
	scene.demo.is_paused = true
	scene._update_label()
	context.equal(scene._label.text.get_slice("\n", 0), "Delayed spectator | PAUSED", "input gap does not replace the pause state")
	context.equal(scene._label.text.contains("Missing confirmed frame 0 | 2 later frames received."), true, "paused startup names the known reordered gap")
	scene.demo.is_paused = false
	context.equal(scene.demo.stream.receive_packet(scene.demo.stream.encode_row(0, row), 0), Types.Code.OK, "first gap receives its original input")
	context.equal(scene.demo.viewer.set_playback(2, 4, 4), Types.Code.OK, "delay needs contiguous input beyond the next gap")
	scene._update_label()
	context.equal(
		scene._label.text.get_slice("\n", 0),
		"Delayed spectator | BUFFERING | waiting for confirmed frame 2 (1 later frame received)",
		"known missing input explains why viewing delay cannot release buffered rows",
	)
	scene.demo.is_paused = true
	scene._update_label()
	context.equal(scene._label.text.get_slice("\n", 0), "Delayed spectator | PAUSED", "caller pause remains distinct from a network input gap")
	context.equal(scene._label.text.contains("Buffered 2 confirmed frames | Later rows 1"), true, "paused feedback separates contiguous input from retained rows beyond a gap")
	context.equal(scene._label.text.contains("Missing confirmed frame 2 | 1 later frame received."), true, "paused delay exposes the actual known gap separately")
	var before: PackedByteArray = scene.demo.game.canonical_bytes()
	context.equal(scene.demo.step_viewer(), Types.Code.PREDICTION_STALL, "deliberate viewing delay still refuses a single step")
	scene._update_label()
	context.bytes_equal(scene.demo.game.canonical_bytes(), before, 0, "gap feedback never consumes buffered input")
	context.equal(scene._label.text.contains("Missing confirmed frame 2"), true, "refused inspection retains the missing-frame explanation")
	scene.demo.is_paused = false
	context.equal(scene.demo.viewer.set_playback(0, 4, 4), Types.Code.OK, "release delay to consume recovered prefix")
	for frame: int in 2:
		context.equal(scene.demo.step_viewer(), Types.Code.OK, "play newly contiguous original prefix")
	scene.demo.is_paused = false
	scene._update_label()
	context.equal(
		scene._label.text.get_slice("\n", 0),
		"Delayed spectator | BUFFERING | waiting for confirmed frame 2 (1 later frame received)",
		"feedback follows the remaining gap after playback",
	)
	context.equal(scene.demo.stream.receive_packet(scene.demo.stream.encode_row(2, row), 0), Types.Code.OK, "last missing original row recovers viewing")
	scene.demo.is_paused = false
	scene._update_label()
	context.equal(scene._label.text.get_slice("\n", 0), "Delayed spectator | WATCHING", "contiguous recovery restores normal watching")
	context.equal(scene._label.text.contains("Buffered 2 confirmed frames | Later rows 0"), true, "feedback moves recovered rows into the playable backlog")
	scene.demo.is_paused = true
	scene._update_label()
	context.equal(scene._label.text.contains("Missing confirmed frame"), false, "contiguous recovery removes the paused gap notice")
	for frame: int in 2:
		context.equal(scene.demo.step_viewer(), Types.Code.OK, "recovered rows remain playable")
	context.equal(scene.demo.game.frame, 4, "healthy continuation consumes every original row once")
	var reference: Game = Game.new()
	var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
	for frame: int in 4:
		context.equal(reference.simulate_frame(frame, Types.FrameInputs.new(row, statuses)), true, "independent original confirmed row")
	context.bytes_equal(scene.demo.game.canonical_bytes(), reference.canonical_bytes(), 4, "recovered viewing equals the independent original prefix")
	scene.demo.is_paused = false
	scene._update_label()
	context.equal(scene._label.text.get_slice("\n", 0), "Delayed spectator | BUFFERING | waiting for confirmed input", "drained healthy stream waits for host progress")
	scene.demo.is_paused = true
	scene._update_label()
	context.equal(scene._label.text.contains("Missing confirmed frame"), false, "ordinary future host input is not reported as a known gap")
	context.equal(scene.demo.stream.receive_packet(scene.demo.stream.encode_row(5, row), 0), Types.Code.OK, "create a later paused gap")
	scene._update_label()
	context.equal(scene._label.text.contains("Missing confirmed frame 4 | 1 later frame received."), true, "paused notice follows the current host gap")
	scene.demo.lose_host_connection()
	scene._update_label()
	context.equal(scene._label.text.contains("Missing confirmed frame"), false, "host loss replaces recoverable missing-input guidance")
	scene.free()


# Value: protects=live viewing delay changes preserve canonical progress; fails_when=adjustment rewinds or resamples;
# why_new=policy API had no playable control; seam=none
func _viewing_delay(context: RefCounted) -> void:
	var demo: Demo = Demo.new()
	context.equal(demo.has_method("set_viewing_delay"), true, "demo exposes viewing delay adjustment")
	if not demo.has_method("set_viewing_delay"):
		return
	context.equal(demo.call("set_viewing_delay", 0), Types.Code.NOT_CONFIGURED, "delay needs a configured viewer")
	context.equal(demo.start(), Types.Code.OK, "start delay adjustment")
	for tick: int in range(60):
		context.equal(demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "original changing host history")
	var frame: int = demo.game.frame
	var host_frame: int = demo.host.loop.game.frame
	var canonical: PackedByteArray = demo.game.canonical_bytes()
	context.equal(demo.call("set_viewing_delay", 0), Types.Code.OK, "remove viewing delay")
	context.equal(demo.viewer.playback_policy(), PackedInt64Array([0, 4, 4]), "adjustment preserves catchup policy")
	context.equal(demo.game.frame, frame, "adjustment does not advance viewer immediately")
	context.equal(demo.host.loop.game.frame, host_frame, "adjustment never advances host")
	context.bytes_equal(demo.game.canonical_bytes(), canonical, frame, "adjustment preserves displayed state")
	context.equal(demo.tick(Game.LEFT), Types.Code.OK, "service reduced delay")
	context.equal(demo.game.frame - frame, 4, "reduced delay catches up within ordinary work budget")
	frame = demo.game.frame
	context.equal(demo.call("set_viewing_delay", 30), Types.Code.OK, "increase viewing delay")
	for tick: int in range(8):
		context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "host keeps playing while new cushion fills")
	context.equal(demo.game.frame, frame, "larger delay waits without rewinding")
	demo.is_paused = true
	context.equal(demo.call("set_viewing_delay", 1), Types.Code.OK, "delay changes while paused")
	context.equal(demo.is_paused, true, "delay adjustment does not resume viewer")
	for invalid: int in [-1, Demo.Config.new().queue_capacity]:
		context.equal(demo.call("set_viewing_delay", invalid), Types.Code.INVALID_CONFIGURATION, "invalid viewing delay refused")
		context.equal(demo.viewer.playback_policy(), PackedInt64Array([1, 4, 4]), "invalid adjustment preserves policy")
	context.equal(demo.finish_host(), Types.Code.OK, "stop at original host boundary")
	for tick: int in range(20):
		demo.tick(0)
	context.equal(demo.call("set_viewing_delay", 30), Types.Code.OK, "closed tail accepts policy without reholding rows")
	demo.is_paused = false
	for tick: int in range(80):
		demo.tick(0)
	context.equal(demo.viewer.is_complete(), true, "clean ending releases adjusted delay")
	context.bytes_equal(demo.game.canonical_bytes(), demo.host.loop.game.canonical_bytes(), demo.game.frame, "adjusted playback equals original corrected host")
	context.equal(demo.call("set_viewing_delay", 0), Types.Code.TERMINATED, "completed viewing cannot be revived")
	context.equal(demo.start(), Types.Code.OK, "restart fresh viewing")
	context.equal(demo.viewer.playback_policy(), PackedInt64Array([12, 4, 4]), "restart restores default viewing delay")


# Value: protects=caller-selected bounded catch-up preserves canonical playback; fails_when=rate is ignored; why_new=default-rate tests cannot vary service; seam=none
func _catchup_speed(context: RefCounted) -> void:
	var empty: Demo = Demo.new()
	context.equal(empty.has_method("set_catchup_speed"), true, "demo exposes bounded catch-up adjustment")
	if not empty.has_method("set_catchup_speed"):
		return
	context.equal(empty.call("set_catchup_speed", 1), Types.Code.NOT_CONFIGURED, "catch-up adjustment needs a viewer")
	for speed: int in [1, 4]:
		var demo: Demo = Demo.new()
		context.equal(demo.start(), Types.Code.OK, "start catch-up scenario")
		demo.is_paused = true
		for tick: int in range(50):
			context.equal(demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "host builds an original confirmed backlog")
		var before: Array = _service_observation(demo)
		context.equal(demo.call("set_catchup_speed", speed), Types.Code.OK, "select catch-up speed while paused")
		context.equal(demo.viewer.playback_policy(), PackedInt64Array([12, 4, speed]), "catch-up adjustment preserves delay and threshold")
		before[10] = demo.viewer.playback_policy()
		context.equal(_service_observation(demo), before, "rate selection does not service host or viewer or change pause")
		for invalid: int in [-1, 0, Demo.Config.new().queue_capacity + 1]:
			context.equal(demo.call("set_catchup_speed", invalid), Types.Code.INVALID_CONFIGURATION, "invalid catch-up speed refused")
			context.equal(_service_observation(demo), before, "invalid catch-up speed preserves policy and match")
		context.equal(demo.tick(Game.LEFT), Types.Code.OK, "paused host still plays after adjustment")
		context.equal(demo.game.frame, 0, "rate selection keeps viewer paused")
		demo.is_paused = false
		for tick: int in range(3):
			var frame: int = demo.game.frame
			context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "service selected catch-up rate")
			context.equal(demo.game.frame - frame, speed, "each backlog tick obeys selected service bound")
		var expected: Game = Game.new()
		for frame: int in range(demo.game.frame):
			var rows: Array[PackedByteArray] = [PackedByteArray([Game.RIGHT | Game.FIRE]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(expected.simulate_frame(frame, Types.FrameInputs.new(rows, statuses)), true, "independent original-input prefix")
		context.bytes_equal(demo.game.canonical_bytes(), expected.canonical_bytes(), demo.game.frame, "rate does not change canonical viewed history")
		demo.viewer.terminate(Types.Code.PROTOCOL_FAILED)
		context.equal(demo.call("set_catchup_speed", 2), Types.Code.TERMINATED, "rate selection cannot revive failed viewing")
		context.equal(demo.start(), Types.Code.OK, "fresh restart after custom catch-up")
		context.equal(demo.viewer.playback_policy(), PackedInt64Array([12, 4, 4]), "restart restores default catch-up rate")


# Value: protects=playable catch-up rate keys respect bounds and pause; fails_when=keys are missing or repeat on held input; why_new=API controls bypass keyboard; seam=scene input
func _catchup_control(context: RefCounted) -> void:
	_pointer_policy_controls(context)
	var scene: Node2D = Scene.new()
	scene._ready()
	scene.demo.is_paused = true
	var before: Array = _service_observation(scene.demo)
	var key: InputEventKey = InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_O
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[2], 5, "unshifted O raises catch-up without layout punctuation")
	key.keycode = KEY_I
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[2], 4, "unshifted I lowers catch-up without layout punctuation")
	key.keycode = KEY_COMMA
	key.pressed = false
	scene._unhandled_key_input(key)
	key.pressed = true
	key.echo = true
	scene._unhandled_key_input(key)
	context.equal(_service_observation(scene.demo), before, "release and repeat do not change catch-up rate")
	key.echo = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy(), PackedInt64Array([12, 4, 3]), "comma lowers catch-up speed")
	context.equal(scene._label.text.contains("at most 3 per tick"), true, "feedback shows selected rate")
	for press: int in range(5):
		scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[2], 1, "slower key stops at one frame per tick")
	key.keycode = KEY_PERIOD
	for press: int in range(140):
		scene._unhandled_key_input(key)
	context.equal(scene.demo.viewer.playback_policy()[2], Demo.Config.new().queue_capacity, "faster key stops at bounded ring capacity")
	context.equal(scene._label.text.contains("I / Comma: slower catch-up | O / Period: faster catch-up"), true, "help exposes catch-up controls")
	before[10] = scene.demo.viewer.playback_policy()
	context.equal(_service_observation(scene.demo), before, "catch-up keys do not service or resume viewing")
	scene.free()


# Value: protects=one-shot catch-up consumes buffered rows within delay; fails_when=skips history or samples host; why_new=rate controls need ticks; seam=none
func _catchup_once(context: RefCounted) -> void:
	var empty: Demo = Demo.new()
	context.equal(empty.has_method("catch_up_viewer"), true, "viewer exposes one-shot catch-up")
	if not empty.has_method("catch_up_viewer"):
		return
	context.equal(empty.call("catch_up_viewer"), Types.Code.NOT_CONFIGURED, "catch-up requires started viewing")
	for clean_end: bool in [false, true]:
		var demo: Demo = Demo.new()
		context.equal(demo.start(), Types.Code.OK, "start buffered catch-up")
		context.equal(demo.call("catch_up_viewer"), Types.Code.PREDICTION_STALL, "empty viewing cannot invent rows")
		context.equal(demo.is_paused, true, "one-shot inspection pauses continuous viewing")
		var original: Game = Game.new()
		var history: Array[PackedByteArray] = [original.canonical_bytes()]
		for tick: int in range(80):
			var buttons: int = Game.RIGHT | (Game.FIRE if tick % 5 < 3 else Game.LEFT)
			context.equal(demo.tick(buttons), Types.Code.OK, "host builds original confirmed backlog")
			var rows: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(tick)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(original.simulate_frame(tick, Types.FrameInputs.new(rows, statuses)), true, "independent changing-input history")
			history.append(original.canonical_bytes())
		if clean_end:
			context.equal(demo.finish_host(), Types.Code.OK, "close original host input")
			for tick: int in range(20):
				demo.tick(0)
		context.equal(demo.set_catchup_speed(1), Types.Code.OK, "ordinary continuous viewing uses slow rate")
		var host_frame: int = demo.host.loop.game.frame
		var host_tick: int = demo.host.tick_count
		var policy: PackedInt64Array = demo.viewer.playback_policy()
		var target: int = demo.game.frame + int(demo.viewer.playback_status().playable_frames)
		context.equal(target > 1, true, "action exercises multiple buffered frames")
		context.equal(demo.call("catch_up_viewer"), Types.Code.TERMINATED if clean_end else Types.Code.OK, "catch-up services buffered prefix and clean end")
		context.equal(demo.game.frame, target, "catch-up reaches configured delayed edge without skipping input")
		context.bytes_equal(demo.game.canonical_bytes(), history[target], target, "catch-up equals independent original canonical prefix")
		context.equal(demo.host.loop.game.frame, host_frame, "catch-up never advances host")
		context.equal(demo.host.tick_count, host_tick, "catch-up never polls or samples host")
		context.equal(demo.viewer.playback_policy(), policy, "one-shot action preserves delay and continuous rate")
		context.equal(demo.is_paused, true, "one-shot catch-up stays paused for inspection")
		context.equal(demo.call("catch_up_viewer"), Types.Code.TERMINATED if clean_end else Types.Code.PREDICTION_STALL, "repeated action cannot invent another frame")
		if clean_end:
			context.equal(demo.viewer.is_complete(), true, "clean catch-up publishes final completion")
		else:
			context.equal(demo.lose_host_connection(), Types.Code.PROTOCOL_FAILED, "stop buffered viewer")
			context.equal(demo.call("catch_up_viewer"), Types.Code.PROTOCOL_FAILED, "catch-up preserves original host-loss reason")
		context.equal(demo.start(), Types.Code.OK, "fresh viewing after catch-up")
		context.equal(demo.is_paused, false, "restart restores continuous playback")


# Value: protects=keyboard catch-up is deliberate and bounded; fails_when=C is missing or repeats; why_new=API tests bypass scene binding; seam=scene input
func _catchup_once_control(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	scene.demo.is_paused = true
	for tick: int in range(50):
		scene.demo.tick(Game.RIGHT)
	var frame: int = scene.demo.game.frame
	var key: InputEventKey = InputEventKey.new()
	key.keycode = KEY_C
	key.pressed = false
	scene._unhandled_key_input(key)
	key.pressed = true
	key.echo = true
	scene._unhandled_key_input(key)
	context.equal(scene.demo.game.frame, frame, "release and held key do not catch up")
	key.echo = false
	var target: int = frame + int(scene.demo.viewer.playback_status().playable_frames)
	scene._unhandled_key_input(key)
	context.equal(scene.demo.game.frame, target, "C consumes currently playable backlog")
	context.equal(scene.demo.is_paused, true, "C leaves viewer paused")
	context.equal(scene._label.text.contains("C: catch up once"), true, "help exposes one-shot catch-up")
	scene.free()


# Value: protects=paused viewers can act before bounded history is lost; fails_when=full buffers hide receive pressure;
# why_new=lost-history tests only check failure after it happens; seam=actual local publication
func _buffer_pressure_feedback(context: RefCounted) -> void:
	for action: String in ["catchup", "terminate", "finish"]:
		var scene: Node2D = Scene.new()
		scene._ready()
		scene.demo.is_paused = true
		for tick: int in range(200):
			if scene.demo.viewer.playback_status().pending_frames == scene.demo.viewer._host_tags.size():
				break
			scene.demo.tick(Game.RIGHT)
		scene._update_label()
		context.equal(scene.demo.viewer.playback_status().pending_frames, scene.demo.viewer._host_tags.size(), "actual publication fills paused viewer")
		context.equal(scene.demo.viewer.status().lifecycle != Types.Lifecycle.TERMINATED, true, "full buffer is recoverable")
		context.equal(scene._label.text.contains("Input buffer full"), true, "pressure is visible before failure")
		context.equal(scene._label.text.contains("C: catch up"), true, "pressure names an available recovery control")
		var host_frame: int = scene.demo.host.loop.game.frame
		match action:
			"catchup":
				var refused_frame: int = scene.demo.next_host_frame
				context.equal(scene.demo.tick(Game.RIGHT), Types.Code.OK, "host continues while the full viewer refuses publication")
				context.equal(scene.demo.viewer_code, Types.Code.NETWORK_BACKPRESSURE, "full buffer refuses the next row")
				context.equal(scene.demo.next_host_frame, refused_frame, "refused row leaves publication at its original frame")
				var retained: PackedByteArray = scene.demo.publisher.prepare_packet().bytes
				host_frame = scene.demo.host.loop.game.frame
				context.equal(scene.demo.catch_up_viewer(), Types.Code.OK, "catch-up releases receive capacity")
				context.equal(scene.demo.host.loop.game.frame, host_frame, "catch-up itself never samples or advances the host")
				context.equal(scene.demo.publisher.prepare_packet().bytes, retained, "catch-up preserves the exact refused packet")
				context.equal(scene.demo.tick(Game.RIGHT), Types.Code.OK, "later tick retries publication")
				context.equal(scene.demo.viewer_code, Types.Code.OK, "publication succeeds after catch-up")
				context.equal(scene.demo.next_host_frame > refused_frame, true, "retry advances beyond the refused row")
				host_frame = scene.demo.host.loop.game.frame
			"terminate":
				scene.demo.viewer.terminate(Types.Code.PROTOCOL_FAILED)
			"finish":
				context.equal(scene.demo.finish_host(), Types.Code.OK, "request clean completion from the host")
				for _tick: int in 20:
					if scene.demo.is_host_finished:
						break
					scene.demo.tick(Game.RIGHT)
				context.equal(scene.demo.is_host_finished, true, "host recovery reaches a fixed final boundary")
				context.equal(scene.demo.viewer.playback_status().input_closed, false, "full buffer holds END behind unsent final rows")
				var final_rows: int = scene.demo.host.loop.game.frame - scene.demo.next_host_frame
				context.equal(final_rows > 0, true, "completion still needs original host rows")
				for _row: int in final_rows:
					context.equal(scene.demo.step_viewer(), Types.Code.OK, "release exactly enough slots for the final rows")
				context.equal(scene.demo.tick(Game.RIGHT), Types.Code.OK, "publisher and stream deliver the final rows and END")
				context.equal(scene.demo.viewer.playback_status().input_closed, true, "authenticated END closes the complete host tail")
				context.equal(scene.demo.viewer.playback_status().available_frames, 0, "closed-tail suppression is exercised while the buffer is still full")
		scene._update_label()
		context.equal(scene._label.text.contains("Input buffer full"), false, "recovered or closed playback clears receive prompt")
		context.equal(scene.demo.host.loop.game.frame, host_frame, "viewer action does not advance host")
		scene.free()


# Value: protects=resume near live input without manual delay edits; fails_when=follow skips history or ignores ownership;
# why_new=one-shot catch-up preserves pause and deliberate delay; seam=none
func _follow_live(context: RefCounted) -> void:
	var empty: Demo = Demo.new()
	context.equal(empty.has_method("follow_live"), true, "viewer exposes continuous live following")
	if not empty.has_method("follow_live"):
		return
	context.equal(empty.call("follow_live"), Types.Code.NOT_CONFIGURED, "follow requires started viewing")
	for speed: int in [1, 4]:
		var demo: Demo = Demo.new()
		context.equal(demo.start(), Types.Code.OK, "start follow-live fixture")
		demo.is_paused = true
		context.equal(demo.set_viewing_delay(32), Types.Code.OK, "hold a deliberate delay")
		context.equal(demo.set_catchup_speed(speed), Types.Code.OK, "set bounded continuous rate")
		var original: Game = Game.new()
		var history: Array[PackedByteArray] = [original.canonical_bytes()]
		for tick: int in range(80):
			var buttons: int = Game.RIGHT | (Game.FIRE if tick % 5 < 3 else Game.LEFT)
			context.equal(demo.tick(buttons), Types.Code.OK, "host builds confirmed backlog")
			var rows: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(tick)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(original.simulate_frame(tick, Types.FrameInputs.new(rows, statuses)), true, "independent original input")
			history.append(original.canonical_bytes())
		var before: Array = _service_observation(demo)
		context.equal(demo.call("follow_live"), Types.Code.OK, "follow releases delay and resumes")
		before[7] = false
		before[10] = PackedInt64Array([0, 0, demo.viewer.playback_status().capacity_frames])
		context.equal(_service_observation(demo), before, "action only updates continuous playback policy")
		for tick: int in range(80, 170):
			var frame: int = demo.game.frame
			var buttons: int = Game.LEFT | (Game.FIRE if tick % 3 == 0 else 0)
			context.equal(demo.tick(buttons), Types.Code.OK, "host continues while viewer follows")
			var rows: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(tick)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(original.simulate_frame(tick, Types.FrameInputs.new(rows, statuses)), true, "extend independent original history")
			history.append(original.canonical_bytes())
			context.equal(demo.game.frame - frame <= demo.viewer.playback_status().capacity_frames, true, "each tick respects the bounded queue capacity")
			context.bytes_equal(demo.game.canonical_bytes(), history[demo.game.frame], demo.game.frame, "live following preserves each canonical prefix")
			context.equal(demo.game.frame, demo.viewer.host_frontier() + 1, "each follow tick reaches the delivered live edge")
		context.equal(demo.game.frame > 0, true, "follow resumes actual playback")
		context.equal(demo.game.frame, demo.viewer.host_frontier() + 1, "bounded live following reaches latest confirmed input")
		demo.is_paused = true
		demo.lose_host_connection()
		before = _service_observation(demo)
		context.equal(demo.call("follow_live"), Types.Code.TERMINATED, "stopped playback refuses following")
		context.equal(_service_observation(demo), before, "refusal preserves stopped playback controls")
	_service_busy(context)


# Value: protects=button and key share follow-live policy; fails_when=controls resume while busy or hide readiness;
# why_new=direct API calls miss actual scene controls; seam=scene controls
func _follow_live_controls(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	context.equal(scene.demo.has_method("follow_live"), true, "follow-live capability exists")
	if not scene.demo.has_method("follow_live"):
		scene.free()
		return
	var button: Button = scene.get_node_or_null("SpectatorControls/Content/FollowLive")
	context.equal(button != null, true, "scene exposes follow-live button")
	if button == null:
		scene.free()
		return
	context.equal(button.focus_mode, Control.FOCUS_NONE, "follow button does not steal gameplay keyboard focus")
	scene.demo.is_paused = true
	var key: InputEventKey = InputEventKey.new()
	key.keycode = KEY_F
	key.pressed = false
	scene._unhandled_key_input(key)
	key.pressed = true
	key.echo = true
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, true, "release and held key do not resume")
	key.echo = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, false, "F resumes continuous following")
	context.equal(scene.demo.viewer.playback_policy()[0], 0, "F clears viewing delay")
	context.equal(scene._label.text.contains("F: follow live"), true, "help distinguishes continuous live following")
	scene.demo.is_paused = true
	scene.demo.set_viewing_delay(12)
	button.pressed.emit()
	context.equal(scene.demo.is_paused, false, "button resumes continuous following")
	context.equal(scene.demo.viewer.playback_policy()[0], 0, "button clears viewing delay")
	scene.demo.is_paused = true
	for tick: int in range(35):
		scene.demo.tick(Game.RIGHT)
	scene.demo.set_viewing_delay(12)
	context.equal(scene.demo.viewer.begin_advance().code, Types.Code.READY, "open owned viewer request")
	scene._update_label()
	context.equal(button.disabled, true, "button disables while viewer request owns playback")
	var before: Array = _service_observation(scene.demo)
	scene._unhandled_key_input(key)
	context.equal(_service_observation(scene.demo), before, "key preserves busy playback")
	scene.demo.viewer.terminate()
	scene._update_label()
	context.equal(button.disabled, true, "stopped playback disables follow-live button")
	scene._unhandled_key_input(key)
	context.equal(_service_observation(scene.demo), before.slice(0, 9) + [Types.Code.TERMINATED, before[10]], "stopped key preserves policy and pause")
	scene.free()


# Value: protects=pause controls preserve active playback ownership; fails_when=P changes pause inside a request;
# why_new=service tests omit keyboard pause; seam=scene controls
func _pause_control_ownership(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	context.equal(scene.demo.set_paused(true), Types.Code.OK, "ordinary pause succeeds")
	var button: Button = scene.get_node_or_null("SpectatorControls/Content/PauseViewer")
	context.equal(button != null, true, "pointer users have pause and resume control")
	if button == null:
		scene.free()
		return
	scene._update_label()
	context.equal(button.text, "Resume viewer (P)", "paused button names resume action")
	context.equal(button.disabled, false, "ordinary paused viewer can resume")
	context.equal(button.focus_mode, Control.FOCUS_NONE, "pause button preserves host keyboard focus")
	button.pressed.emit()
	context.equal(scene.demo.is_paused, false, "pointer resumes viewer")
	context.equal(button.text, "Pause viewer (P)", "resumed button names pause action")
	button.pressed.emit()
	context.equal(scene.demo.is_paused, true, "pointer pauses viewer")
	for tick: int in range(40):
		scene.demo.tick(Game.RIGHT)
	var key: InputEventKey = InputEventKey.new()
	key.keycode = KEY_P
	key.pressed = true
	context.equal(scene.demo.viewer.begin_advance().code, Types.Code.READY, "open playback request before pause")
	scene._update_label()
	context.equal(button.disabled, true, "active request disables pointer pause")
	var before: bool = scene.demo.is_paused
	button.pressed.emit()
	context.equal(scene.demo.is_paused, before, "direct button signal cannot bypass ownership")
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, before, "pause key preserves owned playback request")
	scene.demo.viewer.terminate(Types.Code.PROTOCOL_FAILED)
	scene._update_label()
	context.equal(button.disabled, true, "stopped viewing disables pause control")
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_paused, before, "pause key preserves stopped playback state")
	scene.free()


# Value: protects=invalid host buttons cannot alter spectator clocks; fails_when=narrowing accepts out-of-domain inputs;
# why_new=canonical playback uses valid buttons only; seam=none
func _rejected_host_buttons(context: RefCounted) -> void:
	for buttons: int in [-9223372036854775807, -256, -1, 8, 255, 256, 263, 9223372036854775807]:
		var demo: Demo = Demo.new()
		context.equal(demo.start(), Types.Code.OK, "start invalid-host-input control")
		var before: Array = _service_observation(demo)
		context.equal(demo.tick(buttons), Types.Code.INVALID_CONFIGURATION, "reject host buttons before narrowing")
		context.equal(_service_observation(demo), before, "invalid host buttons preserve both clocks and games")
		context.equal(demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "valid corrected input remains available")
		context.equal(demo.host.loop.game.frame, 1, "corrected retry uses first host frame")


# Value: protects=leaving spectator scene retires host and viewer lifetimes; fails_when=retained drivers still invoke removed games;
# why_new=restart coverage preserves the scene; seam=none
func _scene_exit(context: RefCounted) -> void:
	for mode: String in ["paused", "viewer_request", "host_request", "failed"]:
		var scene: Node2D = Scene.new()
		(Engine.get_main_loop() as SceneTree).root.add_child(scene)
		if not scene.is_inside_tree():
			scene._ready()
		var demo: Demo = scene.demo
		demo.set_paused(true)
		for tick: int in range(40):
			context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "host supplies exit fixture history")
		context.equal(demo.host.start_replay(), Types.Code.OK, "host replay is retained before scene exit")
		var replay: RefCounted = demo.host.replay_player
		var request: Types.Request
		if mode == "viewer_request":
			request = demo.viewer.begin_advance().batch.next_request()
		elif mode == "host_request":
			request = replay.begin_advance().batch.next_request()
		elif mode == "failed":
			demo.lose_host_connection()
		var viewer_bytes: PackedByteArray = demo.game.canonical_bytes()
		var host_bytes: PackedByteArray = demo.host.loop.game.canonical_bytes()
		if not scene.is_inside_tree() and scene.has_method("_exit_tree"):
			scene._exit_tree()
		scene.free()
		context.equal(demo.viewer.status().reason, Types.Code.PROTOCOL_FAILED if mode == "failed" else Types.Code.TERMINATED, "scene exit preserves viewer first cause")
		context.equal(demo.host.loop.session.status().reason, Types.Code.TERMINATED, "scene exit retires host gameplay")
		context.equal(replay.step(), Types.Code.TERMINATED, "retained host replay cannot advance after exit")
		var samples: Array[Demo.Driver.LocalInput] = []
		context.equal(demo.driver.step(40 * Demo.Host.TICK_US, samples).code, Types.Code.TERMINATED, "retained viewer driver cannot advance after exit")
		if request != null:
			if request.writer != null:
				context.equal(request.writer.write_bytes(PackedByteArray([1])), request.writer.Code.EXPIRED_VIEW, "exit expires retained snapshot writer")
			elif request.reader != null:
				context.equal(request.reader.status(), request.reader.Code.EXPIRED_VIEW, "exit expires retained snapshot reader")
			else:
				context.equal(request.inputs.player_count(), -1, "exit expires retained frame input view")
		context.bytes_equal(demo.game.canonical_bytes(), viewer_bytes, 0, "removed viewer game remains unchanged")
		context.bytes_equal(demo.host.loop.game.canonical_bytes(), host_bytes, 40, "removed host game remains unchanged")


# Value: protects=host replay holds live spectator service without killing viewing; fails_when=BUSY consumes a tick or stops the viewer;
# why_new=callback guards omit idle replay mode; seam=none
func _host_replay_tick_ownership(context: RefCounted) -> void:
	for finishing: bool in [false, true]:
		for buttons: int in [Game.RIGHT, -256, 8, 256]:
			var demo: Demo = Demo.new()
			context.equal(demo.start(), Types.Code.OK, "start host replay ownership fixture")
			demo.set_paused(true)
			for tick: int in range(40):
				context.equal(demo.tick(Game.RIGHT), Types.Code.OK, "buffer confirmed rows before host replay")
			if finishing:
				context.equal(demo.finish_host(), Types.Code.OK, "queue host ending before replay hold")
			context.equal(demo.host.start_replay(), Types.Code.OK, "idle host replay owns live host mode")
			var player: RefCounted = demo.host.replay_player
			var before: Array = _service_observation(demo)
			for retry: int in range(2):
				context.equal(demo.tick(buttons), Types.Code.BUSY, "host replay takes precedence over input validation")
				context.equal(_service_observation(demo), before, "replay hold preserves clocks, history and viewer liveness")
				context.equal(demo.host.replay_player == player, true, "replay hold preserves replay ownership")
			demo.host.stop_replay()
			context.equal(demo.tick(Game.LEFT), Types.Code.PREDICTION_STALL if finishing else Types.Code.OK, "spectator service resumes after host replay closes")
			context.equal(demo.viewer.status().reason, Types.Code.OK, "replay hold never becomes viewer failure")
	var finished: Demo = Demo.new()
	context.equal(finished.start(), Types.Code.OK, "start completed-host replay control")
	finished.set_paused(true)
	for tick: int in range(40):
		finished.tick(Game.RIGHT)
	context.equal(finished.finish_host(), Types.Code.OK, "finish control host")
	for tick: int in range(20):
		finished.tick(0)
	context.equal(finished.is_host_finished, true, "control host no longer needs live service")
	context.equal(finished.host.start_replay(), Types.Code.OK, "completed host can replay independently")
	context.equal(finished.tick(256), Types.Code.OK, "idle replay does not block independent final-tail service")
	context.equal(finished.viewer.status().reason, Types.Code.OK, "paused final-tail viewer stays live")


# Value: protects=scene retries transient host replay ownership on the next physics turn;
# fails_when=BUSY is latched as permanent failure; why_new=demo tests bypass the scene's early return; seam=none
func _scene_busy_retry(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	for tick: int in range(40):
		context.equal(scene.demo.tick(Game.RIGHT), Types.Code.OK, "scene supplies original input before replay hold")
	context.equal(scene.demo.host.start_replay(), Types.Code.OK, "scene host enters idle replay mode")
	var before: Array = _service_observation(scene.demo)
	for retry: int in range(2):
		scene._physics_process(0.0)
		context.equal(scene._code, Types.Code.BUSY, "scene reports transient host replay ownership")
		context.equal(_service_observation(scene.demo), before, "held physics turns preserve clocks and inputs")
	scene.demo.host.stop_replay()
	scene._physics_process(0.0)
	context.equal(scene._code, Types.Code.OK, "scene retries once host replay releases ownership")
	context.equal(scene.demo.host.loop.game.frame, 41, "released scene advances the next host input")
	context.equal(scene.demo.viewer.status().reason, Types.Code.OK, "retry preserves healthy viewing")
	context.equal(scene.demo.game.frame > int(before[4]), true, "released scene resumes actual confirmed viewing")
	var original: Game = Game.new()
	for frame: int in range(scene.demo.game.frame):
		var rows: Array[PackedByteArray] = [PackedByteArray([Game.RIGHT]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
		var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
		context.equal(original.simulate_frame(frame, Types.FrameInputs.new(rows, statuses)), true, "independent original confirmed history")
	context.bytes_equal(scene.demo.game.canonical_bytes(), original.canonical_bytes(), original.frame, "resumed viewing retains original canonical prefix")
	scene.demo.host.loop.session.terminate(Types.Code.PROTOCOL_FAILED)
	scene._physics_process(0.0)
	context.equal(scene._code, Types.Code.PROTOCOL_FAILED, "true host failure stops scene service with its original cause")
	context.equal(scene.demo.viewer.status().reason, Types.Code.PROTOCOL_FAILED, "viewer receives the original host failure")
	context.equal(scene.demo.viewer_code, Types.Code.PROTOCOL_FAILED, "viewer result retains the original host failure")
	before = _service_observation(scene.demo)
	scene._physics_process(0.0)
	context.equal(_service_observation(scene.demo), before, "true failure remains stopped on later physics turns")
	scene.free()


# Value: protects=pointer inspection and bounded catch-up share keyboard behavior;
# fails_when=buttons skip delay, advance host or bypass ownership; why_new=keyboard-only controls omit pointer users; seam=scene controls
func _pointer_playback_controls(context: RefCounted) -> void:
	for action: String in ["StepViewer", "CatchUpViewer"]:
		var scene: Node2D = Scene.new()
		scene._ready()
		var button: Button = scene.get_node_or_null("SpectatorControls/Content/" + action)
		context.equal(button != null, true, "pointer users can inspect and catch up viewing")
		if button == null:
			scene.free()
			continue
		context.equal(button.focus_mode, Control.FOCUS_NONE, "viewer button preserves host keyboard focus")
		context.equal(button.disabled, false, "idle input wait still permits paused inspection")
		button.pressed.emit()
		context.equal(scene.demo.is_paused, true, "pointer action pauses while waiting for host input")
		context.equal(scene.demo.game.frame, 0, "pointer action cannot fabricate absent input")
		for tick: int in range(40):
			context.equal(scene.demo.tick(Game.RIGHT | Game.FIRE), Types.Code.OK, "host supplies original buffered inputs")
		var policy: PackedInt64Array = scene.demo.viewer.playback_policy()
		var host_frame: int = scene.demo.host.loop.game.frame
		var confirmation: int = scene.demo.host.loop.session.status().confirmed_frame
		var playable: int = scene.demo.viewer.playback_status().playable_frames
		button.pressed.emit()
		var expected_frame: int = 1 if action == "StepViewer" else playable
		context.equal(scene.demo.game.frame, expected_frame, "pointer action consumes exact eligible confirmed prefix")
		context.equal(scene.demo.host.loop.game.frame, host_frame, "pointer action never samples host")
		context.equal(scene.demo.host.loop.session.status().confirmed_frame, confirmation, "pointer action never changes player confirmation")
		context.equal(scene.demo.viewer.playback_policy(), policy, "one-shot pointer action preserves continuous policy")
		context.equal(scene.demo.is_paused, true, "pointer inspection remains paused")
		var original: Game = Game.new()
		for frame: int in range(expected_frame):
			var rows: Array[PackedByteArray] = [PackedByteArray([Game.RIGHT | Game.FIRE]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(original.simulate_frame(frame, Types.FrameInputs.new(rows, statuses)), true, "independent original input history")
		context.bytes_equal(scene.demo.game.canonical_bytes(), original.canonical_bytes(), expected_frame, "pointer playback matches original canonical prefix")
		if action == "CatchUpViewer":
			button.pressed.emit()
			context.equal(scene.demo.game.frame, expected_frame, "catch-up never bypasses deliberate viewing delay")
		context.equal(scene.demo.set_viewing_delay(0), Types.Code.OK, "remaining buffered rows permit owned request")
		context.equal(scene.demo.viewer.begin_advance().code, Types.Code.READY, "expert owns the next playback request")
		scene._update_label()
		context.equal(button.disabled, true, "active expert request disables pointer action")
		var before: Array = _service_observation(scene.demo)
		button.pressed.emit()
		context.equal(_service_observation(scene.demo), before, "direct button signal cannot bypass active ownership")
		scene.demo.viewer.terminate(Types.Code.PROTOCOL_FAILED)
		scene._update_label()
		context.equal(button.disabled, true, "failed viewer disables pointer action")
		before = _service_observation(scene.demo)
		before[6] = Types.Code.PROTOCOL_FAILED
		button.pressed.emit()
		context.equal(_service_observation(scene.demo), before, "failed viewer remains stopped while reporting its committed failure")
		context.equal(scene.demo.start(), Types.Code.OK, "restart pointer viewing after failure")
		scene.demo.set_paused(true)
		for tick: int in range(40):
			scene.demo.tick(Game.RIGHT | Game.FIRE)
		scene.demo.finish_host()
		for tick: int in range(20):
			scene.demo.tick(0)
		scene._update_label()
		context.equal(button.disabled, false, "clean final tail retains pointer inspection")
		for step: int in range(41 if action == "StepViewer" else 1):
			button.pressed.emit()
		context.equal(scene.demo.viewer.is_complete(), true, "pointer action publishes clean final completion")
		context.equal(button.disabled, true, "completed viewer disables pointer action")
		context.bytes_equal(scene.demo.game.canonical_bytes(), scene.demo.host.loop.game.canonical_bytes(), 40, "pointer final tail preserves complete original history")
		scene.free()


# Value: protects=pointer users can tune bounded delay and catch-up; fails_when=buttons bypass ownership or policy bounds;
# why_new=policy controls currently require punctuation keys; seam=scene controls
func _pointer_policy_controls(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	var actions: PackedStringArray = PackedStringArray(["LessDelay", "MoreDelay", "SlowerCatchUp", "FasterCatchUp"])
	for action: String in actions:
		context.equal(scene.get_node_or_null("SpectatorControls/Content/PlaybackPolicy/" + action) != null, true, "pointer users can tune viewing policy")
		if scene.get_node_or_null("SpectatorControls/Content/PlaybackPolicy/" + action) == null:
			scene.free()
			return
	scene.demo.set_paused(true)
	for tick: int in range(40):
		scene.demo.tick(Game.RIGHT | Game.FIRE)
	for action: String in actions:
		var button: Button = scene.get_node("SpectatorControls/Content/PlaybackPolicy/" + action)
		context.equal(button.focus_mode, Control.FOCUS_NONE, "policy adjustment preserves host keyboard focus")
		var before: Array = _service_observation(scene.demo)
		var policy: PackedInt64Array = scene.demo.viewer.playback_policy()
		button.pressed.emit()
		var expected: PackedInt64Array = policy.duplicate()
		var index: int = 0 if action in ["LessDelay", "MoreDelay"] else 2
		expected[index] += -1 if action in ["LessDelay", "SlowerCatchUp"] else 1
		context.equal(scene.demo.viewer.playback_policy(), expected, "pointer changes exactly one policy setting")
		context.equal(_service_observation(scene.demo).slice(0, 10), before.slice(0, 10), "policy adjustment never samples, delivers or plays input")
	var capacity: int = scene.demo.viewer.playback_status().capacity_frames
	for boundary: int in [0, 1]:
		scene.demo.viewer.set_playback(0 if boundary == 0 else capacity - 1, 4, 1 if boundary == 0 else capacity)
		scene._update_label()
		for action: String in actions:
			var button: Button = scene.get_node("SpectatorControls/Content/PlaybackPolicy/" + action)
			context.equal(button.disabled, (action in ["LessDelay", "SlowerCatchUp"]) == (boundary == 0), "policy buttons expose exact accepted bounds")
			var policy: PackedInt64Array = scene.demo.viewer.playback_policy()
			if button.disabled:
				button.pressed.emit()
				context.equal(scene.demo.viewer.playback_policy(), policy, "direct signal cannot exceed policy bound")
	scene.demo.viewer.set_playback(0, 4, 4)
	context.equal(scene.demo.viewer.begin_advance().code, Types.Code.READY, "expert request owns viewing")
	for terminal: bool in [false, true]:
		if terminal:
			scene.demo.viewer.terminate(Types.Code.PROTOCOL_FAILED)
		scene._update_label()
		for action: String in actions:
			var button: Button = scene.get_node("SpectatorControls/Content/PlaybackPolicy/" + action)
			context.equal(button.disabled, true, "policy tuning disables while owned or stopped")
			var before: Array = _service_observation(scene.demo)
			var policy: PackedInt64Array = scene.demo.viewer.playback_policy()
			button.pressed.emit()
			context.equal(scene.demo.viewer.playback_policy(), policy, "direct signal preserves owned or stopped policy")
			context.equal(_service_observation(scene.demo), before, "refused policy action leaves game and clocks unchanged")
	scene.free()


# Value: protects=stopped viewing identifies actual failed callbacks and recovery; fails_when=only numeric errors appear;
# why_new=terminal feedback checks history and completion but not callback diagnostics; seam=none
func _failure_feedback(context: RefCounted) -> void:
	for kind: int in [Types.Kind.SAVE, Types.Kind.ADVANCE]:
		for captured_before_failure: bool in [false, true]:
			var scene: Node2D = Scene.new()
			scene._ready()
			scene.demo.set_paused(true)
			for tick: int in range(40):
				scene.demo.tick(Game.RIGHT)
			var game: FailingViewerGame = FailingViewerGame.new()
			scene.demo.game = game
			context.equal(scene.demo.driver.configure(scene.demo.viewer, game), Types.Code.OK, "replace viewer callbacks before first playback")
			var original: Game = Game.new()
			for frame: int in range(5):
				context.equal(scene.demo.step_viewer(), Types.Code.OK, "view confirmed input before callback failure")
				var rows: Array[PackedByteArray] = [PackedByteArray([Game.RIGHT]), PackedByteArray([Demo.Host.remote_buttons(frame)])]
				var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
				context.equal(original.simulate_frame(frame, Types.FrameInputs.new(rows, statuses)), true, "independent original viewed prefix")
			context.bytes_equal(game.canonical_bytes(), original.canonical_bytes(), 5, "successful viewing preserves original canonical prefix")
			var prefix: PackedByteArray = PackedByteArray()
			if captured_before_failure:
				prefix = scene.demo.replay_bytes()
				context.equal(prefix.is_empty(), false, "healthy viewed prefix can be saved before failure")
			game.fail_kind = kind
			var code: int = scene.demo.driver.capture_replay_boundary().reason if kind == Types.Kind.SAVE else scene.demo.step_viewer()
			context.equal(code, Types.Code.CALLBACK_FAILED, "actual game callback stops viewing")
			var status: Types.Status = scene.demo.viewer.status()
			context.equal(status.failure_kind, kind, "stopped session retains actual failed request kind")
			context.equal(status.failure_frame, 5, "stopped session retains exact failed callback frame")
			scene._update_label()
			var operation: String = "saving state" if kind == Types.Kind.SAVE else "simulating input"
			var expected: String = "STOPPED: failed while %s at frame 5 (code %d) | R: start again" % [operation, Types.Code.CALLBACK_FAILED]
			context.equal(scene._label.text.contains(expected), true, "viewer explains failed operation, frame and restart")
			context.equal(scene.get_node("SpectatorControls/Content/HostControls/RestartMatch").disabled, false, "failed callback permits fresh match recovery")
			var failed_export: PackedByteArray = scene.demo.replay_bytes()
			context.equal(failed_export.is_empty(), false, "callback failure preserves viewed input before its first export")
			if captured_before_failure:
				context.bytes_equal(failed_export, prefix, 5, "callback failure preserves exact saved viewed prefix")
			context.equal(scene._can_export_replay(), true, "failed viewer keeps its viewed recording saveable")
			var recording: Replay = Replay.new()
			context.equal(recording.decode(failed_export), Replay.DecodeCode.OK, "failed viewer exports portable retained input")
			context.equal(recording.frame_count(), 5, "failed input is excluded from retained viewed recording")
			for frame: int in range(5):
				var inputs: Types.FrameInputs = recording.inputs(frame)
				context.equal(inputs != null, true, "retained replay contains every successfully viewed row")
				if inputs != null:
					context.bytes_equal(inputs.read(0).bytes, PackedByteArray([Game.RIGHT]), frame, "retained replay preserves original local input")
					context.bytes_equal(inputs.read(1).bytes, PackedByteArray([Demo.Host.remote_buttons(frame)]), frame, "retained replay preserves original remote input")
					for player: int in range(2):
						context.equal(inputs.input_status(player), Queue.Status.CONFIRMED, "retained replay preserves finalized player status")
			var replay_game: Game = Game.new()
			var replay_player: Player = Player.new()
			context.equal(replay_player.configure(recording, replay_game, Game.SNAPSHOT_BYTES), Types.Code.OK, "retained failure prefix can replay independently")
			for _step: int in range(7):
				var replay_code: int = replay_player.step()
				context.equal(replay_code in [Types.Code.OK, Types.Code.FRAME_EXHAUSTED], true, "retained failure prefix validates every played boundary")
				if replay_player.is_complete():
					break
			context.equal(
				replay_player.is_final_state_validated(),
				captured_before_failure,
				"retained prefix preserves existing checksum coverage without inventing a final checksum",
			)
			context.bytes_equal(replay_game.canonical_bytes(), original.canonical_bytes(), 5, "failed viewer replay matches independent original prefix")
			var canonical: PackedByteArray = game.canonical_bytes()
			var host_frame: int = scene.demo.host.loop.game.frame
			scene.demo.tick(Game.LEFT)
			scene.demo.lose_host_connection()
			scene._update_label()
			context.equal(scene._label.text.contains(expected), true, "later host service and loss preserve first failure diagnostics")
			context.equal(scene.demo.host.loop.game.frame, host_frame + 1, "failed viewer does not stop host gameplay")
			context.bytes_equal(game.canonical_bytes(), canonical, game.frame, "failed callback cannot consume more buffered input")
			context.bytes_equal(scene.demo.replay_bytes(), failed_export, 5, "later host play and loss preserve exact viewed replay bytes")
			context.equal(scene._can_export_replay(), true, "later host activity preserves retained replay save readiness")
			scene._restart()
			context.equal(scene._label.text.contains("STOPPED"), false, "fresh match clears old failure diagnostics")
			scene.free()
	for code: int in [Types.Code.PROTOCOL_FAILED, Types.Code.SNAPSHOT_FAILED, Types.Code.TERMINATED, Types.Code.DESYNC]:
		var scene: Node2D = Scene.new()
		scene._ready()
		scene.demo.viewer.terminate(code)
		scene._update_label()
		var reason: String = {
			Types.Code.PROTOCOL_FAILED: "host stream failed",
			Types.Code.SNAPSHOT_FAILED: "failed while processing game state",
			Types.Code.TERMINATED: "viewing canceled",
			Types.Code.DESYNC: "state checksum mismatch",
		}[code]
		context.equal(
			scene._label.text.contains("STOPPED: %s (code %d) | R: start again" % [reason, code]),
			true,
			"stopped viewer gives a named cause without inventing a callback frame",
		)
		scene.free()


# Value: protects=host delay controls expose prediction stalls without changing viewer policy or active work;
# fails_when=clicks advance input or bypass viewer ownership; why_new=demo fixes host delay at startup; seam=none
func _host_delay_controls(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	var controls: OptionButton = scene.get_node_or_null("SpectatorControls/Content/HostDelay/Delay")
	context.equal(controls != null, true, "spectator exposes host delivery delay")
	if controls == null:
		scene.free()
		return
	var policy: PackedInt64Array = scene.demo.viewer.playback_policy()
	for index: int in range(3):
		var frame: int = scene.demo.host.loop.game.frame
		controls.item_selected.emit(index)
		context.equal(scene.demo.host.lag_ticks, [0, 3, 12][index], "host delay selects bounded future delivery")
		context.equal(scene.demo.host.loop.game.frame, frame, "delay selection does not simulate input")
		context.equal(scene.demo.viewer.playback_policy(), policy, "host lag leaves viewing policy intact")
		controls.item_selected.emit((index + 1) % 3)
		var key: InputEventKey = InputEventKey.new()
		key.pressed = true
		key.keycode = KEY_AMPERSAND
		key.physical_keycode = [KEY_1, KEY_2, KEY_3][index]
		scene._unhandled_key_input(key)
		context.equal(scene.demo.host.lag_ticks, [0, 3, 12][index], "keyboard selects the same bounded host delivery")
		context.equal(scene.demo.host.loop.game.frame, frame, "keyboard selection does not simulate input")
		context.equal(scene.demo.viewer.playback_policy(), policy, "keyboard host lag preserves viewer policy")
	for tick: int in range(40):
		context.equal(scene.demo.tick(Game.RIGHT | Game.FIRE) in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "long delay preserves host service")
	context.equal(scene.demo.host.stall_count > 0, true, "long delay exposes actual prediction stalls")
	context.equal(scene.demo.set_viewing_delay(0), Types.Code.OK, "release viewer cushion")
	context.equal(scene.demo.viewer.begin_advance().code, Types.Code.READY, "viewer manual work owns composition")
	var key: InputEventKey = InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_AMPERSAND
	key.physical_keycode = KEY_1
	scene._unhandled_key_input(key)
	context.equal(scene.demo.host.lag_ticks, 12, "keyboard cannot bypass current composed ownership")
	controls.item_selected.emit(0)
	context.equal(scene.demo.host.lag_ticks, 12, "current ownership gates stale enabled controls")
	scene._update_label()
	context.equal(controls.disabled, true, "viewer ownership disables host policy changes")
	controls.item_selected.emit(0)
	context.equal(scene.demo.host.lag_ticks, 12, "direct signal cannot bypass composed ownership")
	scene.demo.viewer.terminate()
	scene.demo.finish_host()
	scene._update_label()
	context.equal(controls.disabled, true, "finishing host disables delay changes")
	controls.item_selected.emit(0)
	context.equal(scene.demo.host.lag_ticks, 12, "final tail retains delivery schedule")
	scene._unhandled_key_input(key)
	context.equal(scene.demo.host.lag_ticks, 12, "keyboard preserves final tail delivery schedule")
	scene._restart()
	for modifier: String in ["ctrl_pressed", "alt_pressed", "meta_pressed", "shift_pressed", "echo"]:
		key.set(modifier, true)
		scene._unhandled_key_input(key)
		context.equal(scene.demo.host.lag_ticks, 3, "modified or repeated host shortcut preserves delivery")
		key.set(modifier, false)
	key.pressed = false
	scene._unhandled_key_input(key)
	context.equal(scene.demo.host.lag_ticks, 3, "released host shortcut preserves delivery")
	key.pressed = true
	scene._unhandled_key_input(key)
	context.equal(scene.demo.host.lag_ticks, 0, "ordinary host shortcut remains usable after refusals")
	context.state(scene.demo.host.loop.game.frame, scene.demo.host.loop.game.canonical_bytes())
	scene._exit_tree()
	scene.free()


# Value: protects=host pause drains corrections without new samples while viewer catches up;
# fails_when=paused host advances or pause bypasses ownership; why_new=viewer pause leaves host running; seam=none
func _host_pause(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	var button: Button = scene.get_node_or_null("SpectatorControls/Content/HostDelay/PauseHost")
	context.equal(button != null, true, "spectator exposes independent host pause")
	if button == null:
		scene._exit_tree()
		scene.free()
		return
	context.equal(scene.demo.set_host_paused(false), Types.Code.OK, "healthy running control")
	var reference: Game = Game.new()
	for tick: int in range(40):
		var before: int = scene.demo.host.loop.game.frame
		var buttons: int = Game.RIGHT | (Game.FIRE if before % 3 == 0 else 0)
		context.equal(scene.demo.tick(buttons) in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "prepare delayed host")
		if scene.demo.host.loop.game.frame > before:
			var row: Array[PackedByteArray] = [PackedByteArray([buttons]), PackedByteArray([Demo.Host.remote_buttons(before)])]
			var statuses: PackedInt32Array = PackedInt32Array([Queue.Status.CONFIRMED, Queue.Status.CONFIRMED])
			context.equal(reference.simulate_frame(before, Types.FrameInputs.new(row, statuses)), true, "independent original host history")
	context.equal(scene.demo.host.pending_input_count() > 0, true, "pause begins with real outstanding input")
	var frame: int = scene.demo.host.loop.game.frame
	var policy: PackedInt64Array = scene.demo.viewer.playback_policy()
	button.pressed.emit()
	context.equal(scene.demo.is_host_paused, true, "pointer pauses host")
	context.equal(scene.demo.viewer.playback_policy(), policy, "host pause preserves viewer policy")
	context.equal(scene.demo.is_paused, false, "viewer continues independently")
	context.equal(scene.demo.set_viewing_delay(0), Types.Code.OK, "viewer can drain confirmed cushion")
	for tick: int in range(300):
		context.equal(scene.demo.tick(Game.LEFT) in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "paused host still services pending delivery")
		context.equal(scene.demo.host.loop.game.frame, frame, "paused host never samples or simulates another frame")
	context.equal(scene.demo.host.pending_input_count(), 0, "paused host drains original pending input")
	context.equal(scene.demo.host.loop.session.status().confirmed_frame, frame - 1, "paused host final predictions repaired")
	context.bytes_equal(scene.demo.host.loop.game.canonical_bytes(), reference.canonical_bytes(), frame, "paused host retains original canonical inputs")
	context.equal(scene.demo.game.frame, frame, "viewer catches paused host without ending stream")
	context.bytes_equal(scene.demo.game.canonical_bytes(), reference.canonical_bytes(), frame, "viewer matches repaired original history")
	context.equal(scene.demo.viewer.status().lifecycle == Types.Lifecycle.TERMINATED, false, "long host pause preserves healthy viewing")
	var key: InputEventKey = InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_H
	for modifier: String in ["ctrl_pressed", "alt_pressed", "meta_pressed", "shift_pressed", "echo"]:
		key.set(modifier, true)
		scene._unhandled_key_input(key)
		context.equal(scene.demo.is_host_paused, true, "modified/repeated host pause shortcut refuses")
		key.set(modifier, false)
	scene._unhandled_key_input(key)
	context.equal(scene.demo.is_host_paused, false, "ordinary H resumes host")
	context.equal(scene.demo.tick(Game.LEFT), Types.Code.OK, "resumed host accepts next input")
	context.equal(scene.demo.host.loop.game.frame, frame + 1, "host resumes from held boundary")
	context.equal(scene.demo.host.loop.session.submit_local_input(0, frame + 1, PackedByteArray([Game.RIGHT])).code, Types.Code.OK, "submit sample for owned expert batch")
	context.equal(scene.demo.host.loop.session.begin_advance().code, Types.Code.READY, "expert host work owns pause policy")
	context.equal(scene.demo.set_host_paused(true), Types.Code.BUSY, "controller refuses active host work")
	button.pressed.emit()
	context.equal(scene.demo.is_host_paused, false, "stale pointer cannot bypass ownership")
	scene._update_label()
	context.equal(button.disabled, true, "active work disables host pause")
	scene.demo.host.loop.session.terminate()
	context.equal(scene.demo.set_host_paused(true), Types.Code.TERMINATED, "terminated host cannot resume")
	scene._restart()
	context.equal(scene.demo.is_host_paused, false, "restart resets host pause")
	context.equal(scene.demo.set_host_paused(true), Types.Code.OK, "pause fresh host")
	context.equal(scene.demo.finish_host(), Types.Code.OK, "clean ending allowed while paused")
	context.equal(scene.demo.set_host_paused(false), Types.Code.TERMINATED, "ending host cannot resume")
	scene._update_label()
	context.equal(button.disabled, true, "ending host disables pause")
	context.equal(scene.demo.tick(0), Types.Code.OK, "paused empty host ends normally")
	context.equal(scene.demo.is_host_finished, true, "pause does not hold clean ending")
	context.state(frame, reference.canonical_bytes())
	scene._exit_tree()
	scene.free()


# Value: protects=readable spectator controls in short and narrow windows; fails_when=whole scene shrinks to fit;
# why_new=demo controls are tested without a constrained viewport; seam=none
func _readable_layout(context: RefCounted) -> void:
	var scene: Node2D = Scene.new()
	scene._ready()
	var scroll: ScrollContainer = scene.get_node_or_null("SpectatorControls")
	context.equal(scroll != null, true, "spectator controls scroll instead of shrinking")
	if scroll != null:
		for viewport_size: Vector2 in [Vector2(760, 560), Vector2(360, 300), Vector2(1280, 960)]:
			scene._layout_controls(viewport_size)
			context.equal(scene.scale, Vector2.ONE, "text and pointer targets retain their readable scale")
			context.equal(scroll.size.x <= viewport_size.x and scroll.size.y <= viewport_size.y * 0.55, true, "scroll region fits selected viewport")
			context.equal(scene._controls_content.custom_minimum_size.y > scroll.size.y, true, "overflowing controls remain available through scrolling")
			var board: Rect2 = scene._game_rect(viewport_size)
			context.equal(board.position.y >= scroll.position.y + scroll.size.y, true, "game remains below scrolling controls")
			context.equal(board.end.x <= viewport_size.x and board.end.y <= viewport_size.y, true, "both game panels fit the viewport")
		var before: PackedInt64Array = scene.demo.viewer.playback_policy()
		scene._controls_view.scroll_vertical = 100
		scene._controls_view.scroll_horizontal = 100
		context.equal(scene.demo.viewer.playback_policy(), before, "inspection scrolling preserves playback policy")
	scene._exit_tree()
	scene.free()
