extends RefCounted

# gdlint: disable=max-returns
const SDK = preload("res://addons/signal_fish/signal_fish_client.gd")
const Setup = preload("res://webrtc_setup.gd")
const SDKTypes = preload("res://addons/signal_fish/protocol/sf_types.gd")
const SessionTypes = preload("res://addons/signal_fish/protocol/sf_session_types.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")

var plans: Array[Dictionary] = []
var joined: Array[String] = []
var joiner: SDK
var joiner_generation: String = ""
var armed: bool = false


func observe(client: SDK) -> void:
	client.session_plan.connect(_observe_plan)
	client.player_joined.connect(_observe_join)


func _observe_join(player: SDKTypes.PlayerInfo) -> void:
	if armed and joined.size() < 2:
		joined.append(player.id)


func _observe_plan(plan: SessionTypes.SessionPlanInfo) -> void:
	if plans.size() < 3:
		plans.append(plan.to_dict())


func run(host: Node, evidence: Dictionary) -> bool:
	host.stage = "sdk_generation"
	var client: SDK = host.clients[0]
	var adapter: RefCounted = host.adapters[0]
	var direct: Direct = host.transports[0]
	var initial: Dictionary = adapter.status()
	var room: String = client.get_room_id()
	if plans.size() != 1 or plans[0].generation != initial.generation:
		return _fail(host, "initial_plan")
	armed = true
	JavaScriptBridge.eval("document.body.dataset.fortressGenerationReady = 'true'")
	if not await host._wait(func() -> bool: return JavaScriptBridge.eval("window.fortressGenerationGo || false"), true):
		return false
	if host.local_index == 0:
		# Advance only the sender. The receiver must never see these samples.
		# Keep the completed match's browser progress marker at its final frame.
		var step_code: int = host._attempt_frame(host.frame_count).code
		if step_code != S.Code.OK:
			return _fail(host, "sender_step_%d" % step_code)
		if not await host._wait(func() -> bool: return JavaScriptBridge.eval("window.fortressGenerationJoin || false"), true):
			return false
		if not await _join(host, client.get_room_code()):
			return _fail(host, "late_join")
	var before: Dictionary = _snapshot(host)
	var endpoint_rows: Array = before.network.peers.values()
	if endpoint_rows.size() != 1 or endpoint_rows[0].last_received_frame >= host.frame_count:
		return _fail(host, "input_already_received")
	var latest_remote: int = endpoint_rows[0].last_received_frame
	var rejected: int = direct.status().rejected
	if not await host._wait(func() -> bool: return plans.size() > 1):
		return false
	var roster: Array[String] = []
	for player: RefCounted in client.get_players():
		roster.append(player.id)
	roster.sort()
	var final: Dictionary = adapter.status()
	if plans.size() != 2 or plans[1].generation == initial.generation or plans[1].transport != "webrtc" \
		or plans[1].topology != "mesh" or joined.size() != 1 or roster.size() != 3 or not roster.has(joined[0]) \
		or (host.local_index == 0 and (joined[0] != joiner.get_player_id() or joiner_generation != plans[1].generation)) \
		or client.get_room_id() != room or client.get_player_id() != host.local_uuid or not client.is_authenticated() \
		or not client.is_connected_to_server() or final.route != "restart_required" or final.lifetime_revision <= initial.lifetime_revision \
		or host.meshes[0].get_multiplayer_peer() != null:
		return _fail(host, "retirement")
	var code_rows: Array[int] = []
	var plan_peers: Array[String] = []
	for planned: Dictionary in plans[1].peers:
		plan_peers.append(planned.player_id)
	plan_peers.sort()
	if not await host._wait_passive(func() -> bool: return JavaScriptBridge.eval("window.fortressGenerationChannelsClosed()"), 3000000):
		return _fail(host, "channels")
	if host.local_index == 1 and not JavaScriptBridge.eval("window.fortressReleaseRetiredInput?.() || false"):
		return _fail(host, "release")
	for _turn: int in 3:
		client.poll()
		host.meshes[0].poll()
		host._update_transport_clock()
		var result: Direct.Result = direct.poll(host.transport_us, host._next_token)
		var status: Dictionary = direct.status()
		code_rows.append(result.code)
		if result.code != Direct.Code.WRONG_STATE or result.sent != 0 or result.received != 0 or result.activity != 0 \
			or status.pending_packets != 0 or status.pending_bytes != 0 or status.received_packets != 0 or status.received_bytes != 0 \
			or status.rejected != rejected or not client.is_connected_to_server() or not client.is_authenticated() \
			or not JavaScriptBridge.eval("window.fortressGenerationSocketOpen()"):
			return _fail(host, "poll")
	var after: Dictionary = _snapshot(host)
	if before != after:
		return _fail(host, "state_changed")
	evidence["generation"] = {
		"room": room, "initial": initial.generation, "replacement": plans[1].generation,
		"roster": roster, "plan_peers": plan_peers, "joined": joined[0],
		"initial_revision": initial.lifetime_revision, "retired_revision": final.lifetime_revision,
		"retired_codes": code_rows, "signaling_open": bool(JavaScriptBridge.eval("window.fortressGenerationSocketOpen()")),
		"frame": after.frame, "confirmed": after.confirmed, "latest_remote": latest_remote, "state": after.state.hex_encode(),
	}
	return true


func _join(host: Node, room_code: String) -> bool:
	joiner = SDK.new()
	joiner.session_plan.connect(func(plan: SessionTypes.SessionPlanInfo) -> void: joiner_generation = plan.generation)
	if joiner.configure(Setup.client_config(host.endpoint)) != OK or joiner.connect_to_server() != OK:
		return false
	if not await host._wait_passive(func() -> bool:
		joiner.poll()
		return joiner.is_authenticated(), 5000000):
		return false
	var params: SDK.JoinRoomParams = SDK.JoinRoomParams.new()
	params.game_name = "fortress-webrtc-2"
	params.room_code = room_code
	params.player_name = "late-joiner"
	params.join_only = true
	params.supports_authority = false
	if joiner.join_room(params) != OK:
		return false
	return await host._wait_passive(func() -> bool:
		joiner.poll()
		return joiner.get_room_code() == room_code and not joiner_generation.is_empty(), 5000000)


func close() -> void:
	if is_instance_valid(joiner):
		joiner.close()
		joiner.free()
		joiner = null


func _snapshot(host: Node) -> Dictionary:
	var core: S.Status = host.peers[0].status()
	var game: RefCounted = host.games[0]
	return {"frame": core.current_frame, "confirmed": core.confirmed_frame, "pending_rollback": core.pending_rollback_frame,
		"lifecycle": core.lifecycle, "network": host.peers[0].network_status(),
		"state": game.bytes(), "history": game.history.duplicate(true), "loads": game.loads}


func _fail(host: Node, reason: String) -> bool:
	host.errors.append("sdk_generation_" + reason)
	return false
