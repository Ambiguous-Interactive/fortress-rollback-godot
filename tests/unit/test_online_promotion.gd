extends RefCounted

# Value: protects=lobby mesh promotion decision and example control; fails_when=decision missing, duplicate, stale or unreachable; seam=production lobby and scene
const Lobby = preload("res://examples/online/lobby.gd")
const SceneScript = preload("res://examples/online/online.gd")


class PromotionAdapter:
	extends "res://addons/fortress_rollback/transport/signalfish_adapter.gd"
	var route: String = "relay"
	var follows: bool = true


	func status() -> Dictionary:
		return { "route": route, "lifetime_revision": 1 }


	func follows_transport_plans() -> bool:
		return follows


class Info:
	extends RefCounted
	var protocol_version: int = 3
	var capabilities: PackedStringArray = PackedStringArray(["room_operation_ids"])


class Decision:
	extends RefCounted
	var result_type: String
	var data: Dictionary


	func _init(kind: String = "", payload: Dictionary = { }) -> void:
		result_type = kind
		data = payload


class BaseClient:
	extends Node
	signal protocol_info(info: RefCounted)
	signal room_joined(info: RefCounted)
	signal lobby_state_changed(value: int, players: PackedStringArray, ready: bool)
	signal protocol_error(reason: String)
	signal connection_failed
	signal authentication_error(reason: String)
	signal room_join_failed(code: int, reason: String)
	signal server_error(code: int, reason: String, extra: String)
	signal reconnection_failed
	signal disconnected(code: int, reason: String)
	signal going_away
	signal room_left
	signal reconnected


	func get_room_code() -> String:
		return "ROOM01"


	func get_players() -> Array:
		return []


	func close(_code: int, _reason: String) -> Error:
		return OK


class Client:
	extends BaseClient
	signal mesh_promotion_result(result: RefCounted)
	var promotion_calls: int = 0
	var promotion_code: Error = OK


	func promote_to_mesh() -> Error:
		promotion_calls += 1
		return promotion_code


class MethodOnlyClient:
	extends BaseClient
	var promotion_calls: int = 0


	func promote_to_mesh() -> Error:
		promotion_calls += 1
		return OK


func cases() -> PackedStringArray:
	return PackedStringArray(["promotion_contract", "stale_result_fence", "scene_control"])


func run_case(name: String, context: RefCounted) -> void:
	if name == "promotion_contract":
		_promotion_contract(context)
	elif name == "stale_result_fence":
		_stale_result_fence(context)
	else:
		_scene_control(context)
	context.finish()


func _fixture(client: BaseClient, route: String = "relay") -> Dictionary:
	var lobby: Lobby = Lobby.new()
	var adapter: PromotionAdapter = PromotionAdapter.new()
	adapter.route = route
	lobby.game_match.adapter = adapter
	lobby.client = client
	lobby._info = Info.new()
	lobby._connect_callbacks()
	lobby.state = "playing"
	lobby.is_creator = true
	lobby.backend = "legacy"
	lobby._requested_route = "mesh"
	return { "lobby": lobby, "adapter": adapter, "info": lobby._info }


func _promotion_contract(context: RefCounted) -> void:
	var client: Client = Client.new()
	var fixture: Dictionary = _fixture(client)
	var lobby: Lobby = fixture.lobby
	var adapter: PromotionAdapter = fixture.adapter
	var info: Info = fixture.info
	var decisions: Array[RefCounted] = []
	lobby.mesh_promotion_result.connect(
		func(result: RefCounted) -> void:
			decisions.append(result),
	)
	context.equal(lobby.can_promote_to_mesh(), true, "negotiated relay match creator can request mesh")
	var accepted: Decision = Decision.new("SessionPromoted", { "generation": "10000000-0000-0000-0000-000000000001" })
	context.equal(lobby.promote_to_mesh(), OK, "first promotion request is sent")
	context.equal(client.promotion_calls, 1, "lobby delegates the request to the SDK")
	context.equal(lobby.can_promote_to_mesh(), false, "pending request removes eligibility")
	context.equal(lobby.promote_to_mesh(), ERR_BUSY, "second request while pending is busy")
	context.equal(client.promotion_calls, 1, "busy request never reaches the SDK")
	lobby._callbacks.on_mesh_promotion_result(null)
	lobby._callbacks.on_mesh_promotion_result(RefCounted.new())
	lobby._callbacks.on_mesh_promotion_result(Decision.new("Other", { }))
	lobby._callbacks.on_mesh_promotion_result(Decision.new("SessionPromoted", { }))
	lobby._callbacks.on_mesh_promotion_result(Decision.new("SessionPromoted", { "generation": "" }))
	lobby._callbacks.on_mesh_promotion_result(Decision.new("OperationFailed", { "reason": 5 }))
	context.equal(lobby.can_promote_to_mesh(), false, "malformed results cannot clear the pending fence")
	context.equal(decisions.is_empty(), true, "malformed results are not forwarded")
	client.mesh_promotion_result.emit(accepted)
	context.equal(decisions, [accepted], "server decision forwards through the lobby signal")
	context.equal(lobby.can_promote_to_mesh(), true, "completed decision restores eligibility while relay remains")
	client.mesh_promotion_result.emit(Decision.new("OperationFailed", { "reason": "unsolicited" }))
	context.equal(decisions, [accepted], "unsolicited result is ignored when no request is pending")
	client.promotion_code = ERR_BUSY
	context.equal(lobby.promote_to_mesh(), ERR_BUSY, "SDK refusal is returned unchanged")
	context.equal(lobby.can_promote_to_mesh(), true, "failed request leaves no pending guard")
	client.promotion_code = OK
	adapter.route = "mesh"
	context.equal(lobby.can_promote_to_mesh(), false, "mesh route has nothing to promote")
	context.equal(lobby.promote_to_mesh(), ERR_UNAVAILABLE, "mesh route request is unavailable")
	adapter.route = "relay_required"
	context.equal(lobby.can_promote_to_mesh(), false, "unsupported-topology relay fallback is not a promotable relay plan")
	context.equal(lobby.promote_to_mesh(), ERR_UNAVAILABLE, "relay fallback request is unavailable")
	adapter.route = "relay"
	adapter.follows = false
	context.equal(lobby.can_promote_to_mesh(), false, "lobby must follow validated transport plans")
	adapter.follows = true
	lobby._info = null
	context.equal(lobby.can_promote_to_mesh(), false, "missing protocol info cannot negotiate promotion")
	lobby._info = info
	info.protocol_version = 2
	context.equal(lobby.can_promote_to_mesh(), false, "protocol v2 server cannot negotiate promotion")
	info.protocol_version = 3
	info.capabilities = PackedStringArray(["other"])
	context.equal(lobby.can_promote_to_mesh(), false, "server without room_operation_ids cannot negotiate promotion")
	info.capabilities = PackedStringArray(["room_operation_ids"])
	lobby.state = "failed"
	context.equal(lobby.can_promote_to_mesh(), false, "failed room cannot request promotion")
	lobby.state = "playing"
	lobby.is_creator = false
	context.equal(lobby.can_promote_to_mesh(), false, "only the room creator can request promotion")
	lobby.is_creator = true
	lobby.backend = "native"
	context.equal(lobby.can_promote_to_mesh(), false, "native rooms do not use the GDScript promotion path")
	lobby.backend = "legacy"
	lobby.disconnect_room()
	var method_only: MethodOnlyClient = MethodOnlyClient.new()
	var method_fixture: Dictionary = _fixture(method_only)
	var method_lobby: Lobby = method_fixture.lobby
	context.equal(method_lobby.can_promote_to_mesh(), false, "SDK without a decision signal cannot offer promotion")
	context.equal(method_lobby.promote_to_mesh(), ERR_UNAVAILABLE, "method-only SDK is refused before sending")
	context.equal(method_only.promotion_calls, 0, "method-only SDK is not called")
	method_lobby.disconnect_room()


func _stale_result_fence(context: RefCounted) -> void:
	var old_client: Client = Client.new()
	var fixture: Dictionary = _fixture(old_client)
	var lobby: Lobby = fixture.lobby
	var adapter: PromotionAdapter = fixture.adapter
	var old_callbacks: RefCounted = lobby._callbacks
	var old_decision: Decision = Decision.new("OperationFailed", { "reason": "old room" })
	context.equal(lobby.promote_to_mesh(), OK, "old room starts a pending request")
	lobby.disconnect_room()
	var client: Client = Client.new()
	lobby.client = client
	lobby.game_match.adapter = adapter
	lobby._info = Info.new()
	lobby._connect_callbacks()
	lobby.state = "playing"
	lobby.is_creator = true
	lobby.backend = "legacy"
	lobby._requested_route = "mesh"
	var decisions: Array[RefCounted] = []
	lobby.mesh_promotion_result.connect(
		func(result: RefCounted) -> void:
			decisions.append(result),
	)
	context.equal(lobby.promote_to_mesh(), OK, "fresh room sends its promotion request")
	old_callbacks.on_mesh_promotion_result(old_decision)
	context.equal(decisions.is_empty(), true, "old room decision cannot reach the reconnected lobby")
	context.equal(lobby.can_promote_to_mesh(), false, "old room decision cannot clear the fresh pending request")
	var fresh: Decision = Decision.new("OperationFailed", { "reason": "no webrtc" })
	client.mesh_promotion_result.emit(fresh)
	context.equal(decisions, [fresh], "fresh room decision reaches the lobby once")
	context.equal(lobby.can_promote_to_mesh(), true, "fresh room result releases its pending request")
	lobby.disconnect_room()


func _scene_control(context: RefCounted) -> void:
	var client: Client = Client.new()
	var fixture: Dictionary = _fixture(client)
	var lobby: Lobby = fixture.lobby
	var node: Node2D = SceneScript.new()
	node.set("controller", lobby)
	node.call("_ready")
	var button: Button = node.get("promote_button")
	var status: Label = node.get("_status")
	context.equal(button != null, true, "online scene exposes a mesh promotion control")
	if button == null:
		lobby.disconnect_room()
		node.free()
		return
	context.equal(button.disabled, false, "eligible relay room enables the promotion control")
	button.pressed.emit()
	context.equal(client.promotion_calls, 1, "promotion control requests the server plan")
	context.equal(status.text.contains("requested"), true, "status shows the pending request")
	context.equal(button.disabled, true, "button disables while the request is pending")
	client.mesh_promotion_result.emit(Decision.new("SessionPromoted", { "generation": "10000000-0000-0000-0000-000000000001" }))
	node.call("_update_status")
	context.equal(status.text.contains("accepted"), true, "status shows the server acceptance")
	context.equal(button.disabled, false, "button returns until the accepted plan changes the route")
	button.pressed.emit()
	context.equal(client.promotion_calls, 2, "second eligible press requests another decision")
	client.mesh_promotion_result.emit(Decision.new("OperationFailed", { "reason": "seat lacks webrtc" }))
	node.call("_update_status")
	context.equal(status.text.contains("seat lacks webrtc"), true, "status shows the server refusal reason")
	context.equal(status.text.contains("continues on relay"), true, "status explains the relay fallback")
	button.pressed.emit()
	context.equal(client.promotion_calls, 3, "third eligible press requests a decision")
	var controls: String = "\u0001\u000a\u000d\u007f\u0085\u061c\u200e\u200f\u2028\u2029\u202e\u2066\u2069\ufeff"
	var before_lines: int = status.text.count("\n")
	client.mesh_promotion_result.emit(Decision.new("OperationFailed", { "reason": controls + "x".repeat(400) }))
	node.call("_update_status")
	for code: int in [1, 10, 13, 127, 133, 0x061C, 0x200E, 0x200F, 0x2028, 0x2029, 0x202E, 0x2066, 0x2069, 0xFEFF]:
		context.equal(status.text.contains("\\u%04x" % code), true, "control U+%04X is escaped in the status label" % code)
	context.equal(status.text.count("\n"), before_lines, "escaped reason adds no status lines")
	context.equal(SceneScript._promotion_reason_text("x".repeat(300)), "x".repeat(253) + "...", "reason text is bounded to 256 displayed characters")
	context.equal(SceneScript._promotion_reason_text(String.chr(1).repeat(300)), "\\u0001".repeat(42) + "...", "escaped reason expansion stays within the bound")
	context.equal(SceneScript._promotion_reason_text("x".repeat(256)), "x".repeat(256), "exact bound keeps every character")
	context.equal(SceneScript._promotion_reason_text("x".repeat(257)), "x".repeat(253) + "...", "one over the bound truncates inside it")
	context.equal(SceneScript._promotion_reason_text(42), "", "non-string reason is omitted")
	lobby.is_creator = false
	node.call("_update_status")
	context.equal(button.disabled, true, "ineligible room disables the promotion control")
	button.pressed.emit()
	context.equal(client.promotion_calls, 3, "ineligible press sends nothing")
	context.equal(status.text.contains("unavailable"), true, "ineligible press explains the refusal")
	lobby.disconnect_room()
	node.free()
