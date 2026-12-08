extends RefCounted

# gdlint: disable=max-returns
const SDK = preload("res://addons/signal_fish/signal_fish_client.gd")
const Setup = preload("res://webrtc_setup.gd")
const SDKMesh = preload("res://addons/signal_fish/webrtc/sf_webrtc_mesh.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const SDKTypes = preload("res://addons/signal_fish/protocol/sf_types.gd")
const SessionTypes = preload("res://addons/signal_fish/protocol/sf_session_types.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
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
	if plans.size() < 5:
		plans.append(plan.to_dict())


func run(host: Node, evidence: Dictionary) -> bool:
	host.stage = "sdk_generation"
	var client: SDK = host.clients[0]
	var adapter: RefCounted = host.adapters[0]
	var direct: Direct = host.transports[0]
	var initial: Dictionary = adapter.status()
	var room: String = client.get_room_id()
	var replacement: String = JavaScriptBridge.eval("window.fortressPlanReplacement || ''")
	if plans.size() != 1 or plans[0].generation != initial.generation:
		return _fail(host, "initial_plan")
	armed = true
	JavaScriptBridge.eval("document.body.dataset.fortressGenerationReady = 'true'")
	if not await host._wait(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressGenerationGo || false"),
		true,
	):
		return false
	if host.local_index == 0:
		# Advance only the sender. The receiver must never see these samples.
		# Keep the completed match's browser progress marker at its final frame.
		var step_code: int = host._attempt_frame(host.frame_count).code
		if step_code != S.Code.OK:
			return _fail(host, "sender_step_%d" % step_code)
		if replacement.is_empty():
			if not await host._wait(
				func() -> bool:
					return JavaScriptBridge.eval("window.fortressGenerationJoin || false"),
				true,
			):
				return false
			if not await _join(host, client.get_room_code()):
				return _fail(host, "late_join")
		elif not await host._wait(
			func() -> bool:
				return JavaScriptBridge.eval("Boolean(window.fortressPlanInputHeld)"),
			true,
		):
			return false
	var before: Dictionary = _snapshot(host)
	var endpoint_rows: Array = before.network.peers.values()
	if endpoint_rows.size() != 1 or endpoint_rows[0].last_received_frame >= host.frame_count:
		return _fail(host, "input_already_received")
	var latest_remote: int = endpoint_rows[0].last_received_frame
	var rejected: int = direct.status().rejected
	if not replacement.is_empty():
		return await _run_retained(host, evidence, replacement, initial, before, latest_remote, rejected)
	if not await host._wait(
		func() -> bool:
			return plans.size() > 1,
	):
		return false
	var roster: Array[String] = []
	for player: RefCounted in client.get_players():
		roster.append(player.id)
	roster.sort()
	var final: Dictionary = adapter.status()
	if (
		(
			(
				plans.size() != 2 or plans[1].generation == initial.generation or plans[1].transport != "webrtc" \
						or plans[1].topology != "mesh"
				or joined.size() != 1 or roster.size() != 3 or not roster.has(joined[0])
			) \
					or (host.local_index == 0 and (joined[0] != joiner.get_player_id() or joiner_generation != plans[1].generation)) \
					or client.get_room_id() != room
			or client.get_player_id() != host.local_uuid or not client.is_authenticated()
		) \
				or not client.is_connected_to_server()
		or final.route != "restart_required" or final.lifetime_revision <= initial.lifetime_revision
	) \
			or host.meshes[0].get_multiplayer_peer() != null:
		return _fail(host, "retirement")
	var plan_peers: Array[String] = []
	for planned: Dictionary in plans[1].peers:
		plan_peers.append(planned.player_id)
	plan_peers.sort()
	if not await host._wait_passive(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressGenerationChannelsClosed()"),
		3000000,
	):
		return _fail(host, "channels")
	if host.local_index == 1 and not JavaScriptBridge.eval("window.fortressReleaseRetiredInput?.() || false"):
		return _fail(host, "release")
	var code_rows: Array[int] = _refuse_polls(host, rejected)
	if code_rows.size() != 3:
		return _fail(host, "poll")
	var after: Dictionary = _snapshot(host)
	if before != after:
		return _fail(host, "state_changed")
	evidence["generation"] = {
		"room": room,
		"initial": initial.generation,
		"replacement": plans[1].generation,
		"roster": roster,
		"plan_peers": plan_peers,
		"joined": joined[0],
		"initial_revision": initial.lifetime_revision,
		"retired_revision": final.lifetime_revision,
		"retired_codes": code_rows,
		"signaling_open": bool(JavaScriptBridge.eval("window.fortressGenerationSocketOpen()")),
		"frame": after.frame,
		"confirmed": after.confirmed,
		"latest_remote": latest_remote,
		"state": after.state.hex_encode(),
	}
	return true


func _run_retained(host: Node, evidence: Dictionary, mode: String, initial: Dictionary, before: Dictionary, latest_remote: int, rejected: int) -> bool:
	var mesh: SDKMesh = host.meshes[0]
	var multiplayer_peer: WebRTCMultiplayerPeer = mesh.get_multiplayer_peer()
	var client: SDK = host.clients[0]
	var room: String = client.get_room_id()
	var remote: String = initial.offerers.keys()[0]
	var direct: Direct = host.transports[0]
	if multiplayer_peer == null:
		return _fail(host, "retained_multiplayer_peer")
	var expected_changes: int = 2 if mode == "roundtrip" else 1
	var pending: PackedByteArray = PackedByteArray()
	if host.local_index == 0:
		var held: String = JavaScriptBridge.eval("window.fortressPlanInputHeld")
		if not JavaScriptBridge.eval("window.fortressRtc.generationInput.sent.includes(window.fortressPlanInputHeld)"):
			return _fail(host, "retained_sender_bytes")
		pending = held.hex_decode()
		var packets: Array[Peer.Packet] = [Peer.Packet.new(host.memberships[0].identity(remote), pending)]
		if direct.enqueue_batch(packets) != Direct.Code.OK or direct.status().pending_bytes != pending.size():
			return _fail(host, "retained_queue")
	elif not await _queue_retained_input(host, multiplayer_peer, remote):
		return _fail(host, "retained_native_queue")
	JavaScriptBridge.eval("document.body.dataset.fortressPlanDispatchReady = 'true'")
	var authorities: Array[Dictionary] = [{ "generation": initial.generation, "uuid": remote, "initiate": initial.offerers[remote], "revision": initial.lifetime_revision }]
	for step: int in range(1, 2 + expected_changes):
		if not await host._wait(
			func() -> bool:
				return plans.size() > step \
						and JavaScriptBridge.eval("window.fortressObservePlanStage(%d)" % step),
		):
			return _fail(host, "retained_stage_%d" % step)
		var live_roster: PackedStringArray = PackedStringArray()
		for player: RefCounted in client.get_players():
			live_roster.append(player.id)
		live_roster.sort()
		var applied: Dictionary = host.adapters[0].status()
		var plan: Dictionary = plans[step]
		var offer: Dictionary = plan.peers[0] if plan.peers.size() == 1 else { }
		if (
			(
				(
					plans.size() != step + 1 or not joined.is_empty() or client.get_room_id() != room or client.get_player_id() != host.local_uuid \
							or live_roster != host.memberships[0].roster()
					or mesh.get_multiplayer_peer() != multiplayer_peer or applied.route != "mesh"
				) \
						or plan.transport != "webrtc"
				or plan.topology != "mesh" or applied.generation != plan.generation
			) \
					or applied.offerers != { remote: offer.get("initiate") }
			or offer.get("player_id") != remote
		) \
				or applied.lifetime_revision != initial.lifetime_revision + step - 1:
			return _fail(host, "retained_authority_%d" % step)
		authorities.append({ "generation": applied.generation, "uuid": remote, "initiate": applied.offerers[remote], "revision": applied.lifetime_revision })
		JavaScriptBridge.eval("document.body.dataset.fortressPlanStage = '%d'" % step)
	if not await host._wait(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressReplacementChannelsOpen()"),
	):
		return _fail(host, "replacement_channels")
	if mesh.get_multiplayer_peer() != multiplayer_peer:
		return _fail(host, "retained_multiplayer_peer")
	if host.local_index == 1 and not JavaScriptBridge.eval("window.fortressReleaseRetiredInput?.() || false"):
		return _fail(host, "retained_release")
	var code_rows: Array[int] = _refuse_polls(host, rejected, pending.size(), multiplayer_peer)
	if code_rows.size() != 3:
		return _fail(host, "retained_poll")
	if host.local_index == 0:
		var reclaimed: Array[Peer.Packet] = direct.reclaim_pending()
		var reclaimed_status: Dictionary = direct.status()
		if (
			reclaimed.size() != 1 or reclaimed[0].to != host.memberships[0].identity(remote) or reclaimed[0].bytes != pending \
					or reclaimed_status.pending_packets != 0
			or reclaimed_status.pending_bytes != 0
		):
			return _fail(host, "retained_reclaim")
	var after: Dictionary = _snapshot(host)
	if before != after:
		return _fail(host, "retained_state_changed")
	var canonical_frame: int = host.frame_count - 2
	var canonical: PackedByteArray = after.history[canonical_frame]
	evidence["retained_plan"] = {
		"room": room,
		"authorities": authorities,
		"initial_revision": initial.lifetime_revision,
		"retired_revision": authorities.back().revision,
		"pending": pending.hex_encode(),
		"staged_in_native": int(host.local_index == 1),
		"native_pending": multiplayer_peer.get_available_packet_count(),
		"confirmed_state": canonical.hex_encode(),
		"retired_codes": code_rows,
		"signaling_open": bool(JavaScriptBridge.eval("window.fortressGenerationSocketOpen()")),
		"frame": after.frame,
		"confirmed": after.confirmed,
		"latest_remote": latest_remote,
		"state": after.state.hex_encode(),
	}
	return true


func _queue_retained_input(host: Node, multiplayer_peer: WebRTCMultiplayerPeer, remote: String) -> bool:
	if not await host._wait_passive(
		func() -> bool:
			return JavaScriptBridge.eval("Boolean(window.fortressQueueRetainedInput)"),
		5000000,
	):
		return false
	var entry: Dictionary = multiplayer_peer.get_peer(Membership.uuid_to_peer_id(remote))
	var channel: WebRTCDataChannel = entry.channels[2]
	var queued: int = channel.get_available_packet_count()
	var replayed: bool = JavaScriptBridge.eval("window.fortressQueueRetainedInput()")
	var after: int = channel.get_available_packet_count()
	if not replayed or after != queued + 1:
		print("SDK_GENERATION_QUEUE replayed=", replayed, " before=", queued, " after=", after)
		return false
	return true


func _refuse_polls(host: Node, rejected: int, pending_bytes: int = 0, retained_peer: WebRTCMultiplayerPeer = null) -> Array[int]:
	var direct: Direct = host.transports[0]
	var client: SDK = host.clients[0]
	var mesh: SDKMesh = host.meshes[0]
	var code_rows: Array[int] = []
	for _turn: int in 3:
		client.poll()
		mesh.poll()
		if retained_peer != null:
			if mesh.get_multiplayer_peer() != retained_peer:
				return []
			retained_peer.poll()
			if mesh.get_multiplayer_peer() != retained_peer or retained_peer.get_available_packet_count() != 0:
				return []
		host._update_transport_clock()
		var result: Direct.Result = direct.poll(host.transport_us, host._next_token)
		var status: Dictionary = direct.status()
		code_rows.append(result.code)
		if (
			(
				(
					result.code != Direct.Code.WRONG_STATE or result.sent != 0 or result.received != 0 or result.activity != 0 \
							or status.pending_packets != int(pending_bytes > 0)
					or status.pending_bytes != pending_bytes
				) \
						or status.received_packets != 0
				or status.received_bytes != 0
			) \
					or status.rejected != rejected
			or not client.is_connected_to_server() or not client.is_authenticated()
		) \
				or not JavaScriptBridge.eval("window.fortressGenerationSocketOpen()"):
			print(
				"SDK_GENERATION_POLL expected_bytes=",
				pending_bytes,
				" result=",
				result.code,
				" status=",
				status,
				" activity=",
				result.activity,
				" sent=",
				result.sent,
				" received=",
				result.received,
			)
			return []
	return code_rows


func _join(host: Node, room_code: String) -> bool:
	joiner = SDK.new()
	joiner.session_plan.connect(
		func(plan: SessionTypes.SessionPlanInfo) -> void:
			joiner_generation = plan.generation,
	)
	if joiner.configure(Setup.client_config(host.endpoint)) != OK or joiner.connect_to_server() != OK:
		return false
	if not await host._wait_passive(
		func() -> bool:
			joiner.poll()
			return joiner.is_authenticated(),
		5000000,
	):
		return false
	var params: SDK.JoinRoomParams = SDK.JoinRoomParams.new()
	params.game_name = "fortress-webrtc-2"
	params.room_code = room_code
	params.player_name = "late-joiner"
	params.join_only = true
	params.supports_authority = false
	if joiner.join_room(params) != OK:
		return false
	return await host._wait_passive(
		func() -> bool:
			joiner.poll()
			return joiner.get_room_code() == room_code and not joiner_generation.is_empty(),
		5000000,
	)


func close() -> void:
	if is_instance_valid(joiner):
		joiner.close()
		joiner.free()
		joiner = null


func _snapshot(host: Node) -> Dictionary:
	var core: S.Status = host.peers[0].status()
	var game: RefCounted = host.games[0]
	return {
		"frame": core.current_frame,
		"confirmed": core.confirmed_frame,
		"pending_rollback": core.pending_rollback_frame,
		"lifecycle": core.lifecycle,
		"network": host.peers[0].network_status(),
		"state": game.bytes(),
		"history": game.history.duplicate(true),
		"loads": game.loads,
	}


func _fail(host: Node, reason: String) -> bool:
	print("SDK_GENERATION_FAILURE ", host.local_index, " ", reason)
	host.errors.append("sdk_generation_" + reason)
	return false
