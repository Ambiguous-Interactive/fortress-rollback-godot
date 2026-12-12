extends RefCounted

# Value: protects=online startup on relay; fails_when=the lobby rejects negotiated relay or waits forever for direct links; seam=production lobby and match
const Fixture = preload("res://tests/unit/test_online_startup.gd")
const Example = preload("res://tests/unit/test_online_example.gd")
const Scene = preload("res://examples/online/online.tscn")
const Lobby = preload("res://examples/online/lobby.gd")
const Match = preload("res://examples/online/match.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Bridge = preload("res://scripts/reference/browser/online_bridge.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const SLOTS: PackedStringArray = [Example.U, Example.V]
const BUTTONS: PackedInt32Array = [Simulation.RIGHT, Simulation.UP]
const PROOF_FRAME: int = 20
const GRACE_US: int = 3000000


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"ready_mesh",
			"relay_plan",
			"explicit_relay_fallback",
			"mesh_room_sizes",
			"missing_links",
			"missing_multiplayer_peer",
			"connection_deadline",
			"wide_relay",
			"wide_mesh_service_budget",
			"large_room_recovery_budgets",
			"live_replan",
			"explicit_fallback_replan",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	if name == "mesh_room_sizes":
		_mesh_room_sizes(context)
	elif name == "connection_deadline":
		_connection_deadline(context)
	elif name == "wide_relay":
		_wide_relay(context)
	elif name == "wide_mesh_service_budget":
		_wide_mesh_service_budget(context)
	elif name == "large_room_recovery_budgets":
		_large_room_recovery_budgets(context)
	elif name in ["live_replan", "explicit_fallback_replan"]:
		_live_replan(context, "relay_plan" if name == "live_replan" else "explicit_relay_fallback")
	else:
		_play_room(name, context)
	context.finish()


class Client:
	extends Fixture.LobbyClient
	var local: String = ""
	var polls: int = 0
	var players: Array[RefCounted] = []


	func get_player_id() -> String:
		return local


	func get_players() -> Array[RefCounted]:
		return players


	func set_ready() -> Error:
		return OK


	func poll() -> void:
		polls += 1
		super.poll()


class Transport:
	extends Example.MeshFixture.Transport

	func get_peers() -> Dictionary:
		var uuid: String = Example.V if local == Example.U else Example.U
		var id: int = Match.Membership.uuid_to_peer_id(uuid)
		return { id: get_peer(id) }


class StartupMesh:
	extends Example.DirectFixture.FakeMesh

	func poll() -> void:
		pass


class Player:
	extends RefCounted
	var id: String


class SceneLobby:
	extends Lobby

	var sizes: PackedInt32Array = []
	var profiles: PackedStringArray = []


	func _connect_selected(_endpoint: String, _name: String, _code: String, _now_us: int, _backend: String, slots: int, route: String) -> Error:
		player_count = slots
		_requested_route = route
		sizes.append(slots)
		profiles.append(_room_game_name())
		return OK


# Value: protects=shipped WebRTC create and join controls; fails_when=the WebRTC profile silently requires two players; seam=online scene buttons and lobby admission
func _mesh_room_sizes(context: RefCounted) -> void:
	var node: Node = Scene.instantiate()
	var lobby: SceneLobby = SceneLobby.new()
	node.set("controller", lobby)
	node.call("_ready")
	var size: SpinBox = node.get("room_size")
	context.equal(size.editable, true, "GDScript WebRTC player count is editable")
	var create: Button = node.get("create_button")
	var join: Button = node.get("join_button")
	var room: LineEdit = node.get("room_code")
	for players: int in range(2, 9):
		size.value = players
		create.pressed.emit()
		room.text = "ROOM01"
		join.pressed.emit()
		var profile: String = "fortress-online-integer" if players == 2 else "fortress-online-integer-%d-mesh" % players
		context.equal(lobby.sizes.slice(-2), PackedInt32Array([players, players]), "both operations use the selected size")
		context.equal(lobby.profiles.slice(-2), PackedStringArray([profile, profile]), "room scope follows the mesh profile")
	node.free()


func _wide_relay(context: RefCounted) -> void:
	for count: int in range(2, 9):
		var client: Client = Client.new()
		for seat: int in count:
			var player: Player = Player.new()
			player.id = "20000000-0000-0000-0000-%012d" % (seat + 1)
			client.players.append(player)
		client.local = client.players[0].get("id")
		var lobby: Lobby = Lobby.new()
		lobby.client = client
		lobby.mesh = StartupMesh.new()
		lobby.state = "lobby"
		lobby.player_count = count
		lobby._requested_route = "relay"
		lobby._config = Fixture.RelayFixture.SDKConfig.new()
		lobby._config.max_buffered_bytes = 4096
		lobby._config.max_outbound_frame_bytes = 4096
		lobby._info = Fixture.RelayFixture.Info.new()
		var game: Match = lobby.game_match
		game.game = Simulation.new(count)
		var code: Error = lobby.ready()
		context.equal(code, OK, "freeze a %d-seat GDScript match" % count)
		context.equal(lobby._room_game_name(), "fortress-online-integer-%d-relay" % count, "join scope includes the size and relay route")
		if code == OK:
			var plan: Fixture.MembershipFixture.Plan = Fixture.MembershipFixture.Plan.new()
			plan.data.topology = "relay"
			plan.data.transport = "relay"
			plan.data.peers.clear()
			client.session_plan.emit(plan)
			lobby._maybe_start_transport(game.adapter.status().route, 0, lobby._connection_revision)
			context.equal(lobby.state, "playing", "start every handshake")
			context.equal(game.poll_protocol_time(1), true, "service every pending handshake")
			var packets: Array[Match.Peer.Packet] = game.peer.drain_outbox()
			context.equal(packets.size(), count - 1, "enqueue one handshake per remote seat")
			_check_handshakes(context, game, packets)
			context.equal(game.peer._core._config.max_snapshot_bytes, game.game.snapshot_bytes(), "reserve the full roster's canonical state")
		lobby.disconnect_room()
	var wrong_plan: Dictionary = _room(context, 0, "ready_mesh")
	var lobby: Lobby = wrong_plan.lobby
	lobby._requested_route = "relay"
	lobby.tick(0, 0)
	context.equal(lobby.state, "failed", "a relay-only lobby refuses a mesh plan")
	context.equal(wrong_plan.transport.direct_sends.is_empty(), true, "the wrong plan cannot publish a handshake")
	lobby.disconnect_room()


func _wide_mesh_service_budget(context: RefCounted) -> void:
	# Rooms above four seats use the large budget; the non-following relay room
	# keeps the default expiry and disables the watch.
	var samples: Array = [
		[2, true, 2000000, 600000],
		[3, true, 4000000, 1200000],
		[4, true, 4000000, 1200000],
		[5, true, 16000000, 6000000],
		[6, true, 16000000, 6000000],
		[7, true, 16000000, 6000000],
		[8, true, 16000000, 6000000],
		[8, false, 2000000, 0],
	]
	for sample: Array in samples:
		var count: int = sample[0]
		var roster: PackedStringArray = []
		for seat: int in count:
			roster.append("20000000-0000-0000-0000-%012d" % (seat + 1))
		var client: Client = Client.new()
		client.local = roster[0]
		var mesh: StartupMesh = StartupMesh.new()
		var game: Match = Match.new()
		game.game = Simulation.new(count)
		game.follow_transport_plans = sample[1]
		context.equal(game.freeze(client, mesh, roster, PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8])), OK, "freeze the selected room profile")
		game.follow_transport_plans = not game.follow_transport_plans
		context.equal(game.freeze(client, mesh, roster, PackedByteArray([2, 3, 4, 5, 6, 7, 8, 9])), ERR_ALREADY_IN_USE, "refuse a second freeze")
		context.equal(game.peer._lifecycle.disconnect_timeout_us, sample[2], "the seat count selects the peer expiry budget")
		var plan: Fixture.MembershipFixture.Plan = Fixture.MembershipFixture.Plan.new()
		plan.data.topology = "relay"
		plan.data.transport = "relay"
		plan.data.peers.clear()
		client.session_plan.emit(plan)
		var config: Fixture.RelayFixture.SDKConfig = Fixture.RelayFixture.SDKConfig.new()
		config.max_buffered_bytes = 4096
		config.max_outbound_frame_bytes = 4096
		context.equal(game.start_transport(client, mesh, config, Fixture.RelayFixture.Info.new(), 0), OK, "start the authorized relay route")
		context.equal(game.fallback._options != null, sample[1], "the frozen mesh policy decides whether fallback is configured")
		var fallback_budget: int = 0 if game.fallback._options == null else game.fallback._options.direct_silence_us
		context.equal(fallback_budget, sample[3], "the fallback silence window follows the same seat tier")
		game.detach()


func _large_room_recovery_budgets(context: RefCounted) -> void:
	# Two-seat rooms keep the SDK default. Three and four seats use the wide
	# attempt; larger rooms use the measured large-room attempt and watch.
	var samples: Array = [[2, 0], [3, 8000], [4, 8000], [5, 30000], [6, 30000], [7, 30000], [8, 30000]]
	for sample: Array in samples:
		context.equal(Lobby.pair_recovery_timeout_ms(sample[0]), sample[1], "the seat count selects the pair recovery attempt budget")
	context.equal(Lobby.LARGE_MESH_PAIR_RECOVERY_MS * 3 * 1000 > 42000000, true, "three large-room attempts cover the measured 42 s signaling hold")
	context.equal(Match.LARGE_MESH_SILENCE_US > 2845000, true, "the large-room watch covers the measured 2.845 s direct gap")
	context.equal(Match.LARGE_MESH_SILENCE_US / 2 > 2845000, true, "the reciprocal half covers the measured 2.845 s direct gap")


func _check_handshakes(context: RefCounted, game: Match, packets: Array[Match.Peer.Packet]) -> void:
	var roster: PackedStringArray = game.membership.roster()
	var limits: Match.Protocol.Limits = Match.Protocol.Limits.new()
	limits.player_count = roster.size()
	var destinations: PackedStringArray = []
	var tokens: Dictionary = { }
	for packet: Match.Peer.Packet in packets:
		destinations.append(game.membership.uuid_for_remote_identity(packet.to))
		var decoded: Match.Protocol.Result = Codec.decode(packet.bytes, limits)
		context.equal(decoded.code, Match.Protocol.Code.OK, "initial handshake decodes")
		if decoded.code == Match.Protocol.Code.OK:
			context.equal(decoded.message.kind, Match.Protocol.Kind.SYNC_REQUEST, "initial handshake is a sync request")
			tokens[decoded.message.token.hex_encode()] = true
	destinations.sort()
	roster.remove_at(game.local_slot)
	context.equal(destinations, roster, "handshakes address every frozen remote exactly once")
	context.equal(tokens.size(), packets.size(), "each remote gets a different handshake token")


func _room(context: RefCounted, index: int, name: String) -> Dictionary:
	var client: Client = Client.new()
	client.local = SLOTS[index]
	var mesh: StartupMesh = StartupMesh.new()
	var transport: Transport = Transport.new()
	transport.local = client.local
	if name == "missing_links":
		transport.blocked[Match.Membership.uuid_to_peer_id(SLOTS[1 - index])] = true
	mesh.transport = null if name == "missing_multiplayer_peer" else transport
	var game: Match = Match.new()
	game.game = Bridge.ObservedGame.new()
	game.follow_transport_plans = true
	var lobby: Lobby = Lobby.new()
	lobby.client = client
	lobby.mesh = mesh
	lobby.game_match = game
	lobby.state = "lobby"
	lobby.has_readied = true
	lobby._config = Fixture.RelayFixture.SDKConfig.new()
	lobby._config.max_buffered_bytes = 4096
	lobby._config.max_outbound_frame_bytes = 4096
	lobby._info = Fixture.RelayFixture.Info.new()
	context.equal(game.freeze(client, mesh, SLOTS, PackedByteArray([index + 1, 2, 3, 4, 5, 6, 7, 8])), OK, "freeze original match")
	var plan: Fixture.MembershipFixture.Plan = Fixture.MembershipFixture.Plan.new()
	match name:
		"relay_plan":
			plan.data.topology = "relay"
			plan.data.transport = "relay"
			plan.data.peers.clear()
		"explicit_relay_fallback":
			plan.data.topology = "host"
			plan.data.transport = "direct"
			plan.data.fallback = "relay"
			plan.data.peers.clear()
		_:
			plan.data.peers = [{ "player_id": SLOTS[1 - index], "initiate": index == 0 }]
	client.session_plan.emit(plan)
	return { "lobby": lobby, "driver": game, "client": client, "mesh": mesh, "transport": transport }


func _play_room(name: String, context: RefCounted) -> void:
	var helper: RefCounted = Example.new()
	var rooms: Array[Dictionary] = [_room(context, 0, name), _room(context, 1, name)]
	var now: int = 0
	var missing_multiplayer_peer: bool = name == "missing_multiplayer_peer"
	var immediate: bool = name not in ["missing_links", "missing_multiplayer_peer"]
	for room: Dictionary in rooms:
		room.lobby.tick(now, 0)
		context.equal(room.lobby.state, "playing" if immediate else "starting", "initial plan permits startup when its route is ready")
		if not immediate:
			room.lobby.tick(GRACE_US - 1, 0)
			context.equal(room.lobby.state, "starting", "wait for all direct links until the grace expires")
			room.lobby.tick(GRACE_US, 0)
			context.equal(room.lobby.state, "playing", "mesh startup hands missing links to fallback at exact grace")
	if not immediate:
		now = GRACE_US
	var relay_sends: PackedInt32Array = [0, 0]
	for turn: int in 160:
		if missing_multiplayer_peer and turn == 55:
			for room: Dictionary in rooms:
				context.equal(room.driver.peer.status().confirmed_frame >= PROOF_FRAME, true, "relay confirms gameplay before a multiplayer peer exists")
				room.mesh.transport = room.transport
		for index: int in 2:
			rooms[index].lobby.tick(now, BUTTONS[index])
			relay_sends[index] += rooms[index].client.sent.size()
		helper._deliver(rooms)
		now += 16667
	var reference: Simulation = Simulation.new()
	for frame: int in PROOF_FRAME:
		var samples: Array[PackedByteArray] = [PackedByteArray([0]), PackedByteArray([0])]
		if frame >= 2:
			samples = [PackedByteArray([BUTTONS[0]]), PackedByteArray([BUTTONS[1]])]
		var inputs: Match.Types.FrameInputs = Match.Types.FrameInputs.new(samples, PackedInt32Array([0, 0]))
		context.equal(reference.simulate_frame(frame, inputs), true, "independent uninterrupted game consumes original inputs")
	for index: int in 2:
		var room: Dictionary = rooms[index]
		var game: Match = room.driver
		var observed: Bridge.ObservedGame = game.game
		context.equal(room.lobby.state, "playing", "both original lobbies stay live")
		context.equal(game.peer.status().confirmed_frame >= PROOF_FRAME, true, "handshake confirms original gameplay on the selected route")
		context.bytes_equal(str(observed.saves.get(PROOF_FRAME, "")).hex_decode(), reference.canonical_bytes(), PROOF_FRAME, "confirmed state matches original inputs")
		context.equal(relay_sends[index] > 0, name != "ready_mesh", "route carries real relay bytes only in the relay cases")
		context.equal(not room.transport.direct_sends.is_empty(), name == "ready_mesh" or missing_multiplayer_peer, "direct sends require an available multiplayer peer")
		room.lobby.disconnect_room()


# Value: protects=frozen gameplay across a relay-to-mesh plan; fails_when=the SDK mesh stays detached or the lobby retires the match; seam=production lobby and match
func _live_replan(context: RefCounted, initial_plan: String) -> void:
	var helper: RefCounted = Example.new()
	var rooms: Array[Dictionary] = [_room(context, 0, initial_plan), _room(context, 1, initial_plan)]
	var phase_sends: Array[PackedInt32Array] = [PackedInt32Array([0, 0]), PackedInt32Array([0, 0])]
	var plan_phase: int = 0
	for turn: int in 340:
		if turn in [75, 220, 300]:
			plan_phase += 1
		for index: int in rooms.size():
			var room: Dictionary = rooms[index]
			var game: Match = room.driver
			if turn in [75, 220, 300]:
				context.equal(game.peer.status().confirmed_frame >= turn - 12, true, "original inputs confirm in phase %d" % (plan_phase - 1))
				_replan(room, index, plan_phase, plan_phase == 1)
			if turn == 76 and room.lobby.state != "playing":
				context.equal(room.lobby.state, "playing", "a valid mesh plan supersedes the initial relay fallback")
				for entry: Dictionary in rooms:
					entry.lobby.disconnect_room()
				return
			if turn == 76:
				context.equal(game.relay.status().pending_packets > 0, true, "relay owns refused output during mesh warmup")
			if turn in [73, 78]:
				room.client.busy = turn == 73
			room.lobby.tick(turn * 16667, BUTTONS[index])
			if turn < 150:
				phase_sends[plan_phase][index] += room.client.sent.size()
			# Direct restoration waits for a quiet relay window or the three-window hold.
			if turn == 219:
				context.equal(not room.transport.direct_sends.is_empty(), true, "fresh mesh carried live input after relay drained")
				room.transport.direct_sends.clear()
		helper._deliver(rooms)
	var reference: Simulation = Simulation.new()
	for frame: int in 210:
		var first: int = BUTTONS[0] if frame >= 2 else 0
		var second: int = BUTTONS[1] if frame >= 2 else 0
		var samples: Array[PackedByteArray] = [PackedByteArray([first]), PackedByteArray([second])]
		context.equal(reference.simulate_frame(frame, Match.Types.FrameInputs.new(samples, PackedInt32Array([0, 0]))), true, "replay the original inputs")
	for index: int in rooms.size():
		var room: Dictionary = rooms[index]
		var game: Match = room.driver
		context.equal(phase_sends[0][index] > 0 and phase_sends[1][index] > 0, true, "relay carries real bytes before and during mesh warmup")
		context.equal(room.mesh.attached, true, "relay can retire links without unsubscribing the SDK")
		context.equal(room.lobby.state, "playing", "original lobby continues after the return to relay")
		context.equal(room.transport.direct_sends.is_empty(), true, "return to relay stops direct publication")
		context.bytes_equal(str(game.game.saves.get(210, "")).hex_decode(), reference.canonical_bytes(), 210, "new confirmations retain original history")
		var frontier: int = game.peer.status().current_frame
		if index == 0:
			_replan(room, index, 1, true)
			context.equal(game.adapter.status().route, "restart_required", "a retired mesh authority cannot reopen links")
		else:
			for generation: int in range(4, 64):
				_replan(room, index, generation, false)
				context.equal(game.adapter.status().route, "relay", "a fresh generation fits the plan history")
			var revision: int = game.adapter.status().lifetime_revision
			_replan(room, index, 63, false)
			context.equal(game.adapter.status().lifetime_revision, revision, "exact repeat uses no generation history")
			_replan(room, index, 64, false)
			context.equal(game.adapter.status().route, "restart_required", "the next generation cannot evict an older fence")
		room.lobby.tick(340 * 16667, BUTTONS[index])
		context.equal(room.lobby.state, "failed", "refused generations retire the old match")
		context.equal(game.peer.status().current_frame, frontier, "a refused plan cannot advance gameplay")
		room.lobby.disconnect_room()


func _replan(room: Dictionary, index: int, generation: int, direct: bool) -> void:
	var plan: Fixture.MembershipFixture.Plan = Fixture.MembershipFixture.Plan.new()
	plan.data.generation = "20000000-0000-0000-0000-%012d" % generation
	plan.data.topology = "mesh" if direct else "relay"
	plan.data.transport = "webrtc" if direct else "relay"
	plan.data.peers = [{ "player_id": SLOTS[1 - index], "initiate": index == 0 }] if direct else []
	room.client.session_plan.emit(plan)


# Value: protects=terminal startup disposition; fails_when=a ready route wins on the expiry turn; seam=production lobby and match
func _connection_deadline(context: RefCounted) -> void:
	for startup: String in ["missing_links", "missing_multiplayer_peer"]:
		for offset: int in [-1, 0, 1]:
			var room: Dictionary = _room(context, 0, startup)
			var lobby: Lobby = room.lobby
			lobby.tick(0, 0)
			context.equal(lobby.state, "starting", "rendezvous is waiting for direct readiness")
			room.transport.blocked.clear()
			var initial_polls: int = room.client.polls
			lobby.tick(Lobby.START_TIMEOUT_US + offset, 0)
			context.equal(lobby.state, "playing" if offset < 0 else "failed", "startup deadline wins at offset %d" % offset)
			context.equal(room.client.polls - initial_polls, int(offset < 0), "expired startup skips buffered SDK traffic")
			var direct_sent: bool = not room.transport.direct_sends.is_empty()
			var relay_sent: bool = not room.client.sent.is_empty()
			context.equal(direct_sent, offset < 0 and startup == "missing_links", "ready direct route sends only before expiry")
			context.equal(relay_sent, offset < 0 and startup == "missing_multiplayer_peer", "absent direct route uses relay only before expiry")
			if offset >= 0:
				context.equal(lobby.message.begins_with("Transport connection timed out."), true, "timeout is the terminal cause")
			lobby.disconnect_room()
