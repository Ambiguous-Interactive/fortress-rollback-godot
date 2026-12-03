extends RefCounted

# Value: protects=online startup on relay; fails_when=the lobby rejects negotiated relay or waits forever for direct links; seam=production lobby and match
const Fixture = preload("res://tests/unit/test_online_startup.gd")
const Example = preload("res://tests/unit/test_online_example.gd")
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
	return PackedStringArray(["ready_mesh", "relay_plan", "explicit_relay_fallback", "missing_links", "connection_deadline", "wide_relay"])


func run_case(name: String, context: RefCounted) -> void:
	if name == "connection_deadline":
		_connection_deadline(context)
	elif name == "wide_relay":
		_wide_relay(context)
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
		return {id: get_peer(id)}


class StartupMesh:
	extends Example.DirectFixture.FakeMesh

	func poll() -> void:
		pass


class Player:
	extends RefCounted
	var id: String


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


func _check_handshakes(context: RefCounted, game: Match, packets: Array[Match.Peer.Packet]) -> void:
	var roster: PackedStringArray = game.membership.roster()
	var limits: Match.Protocol.Limits = Match.Protocol.Limits.new()
	limits.player_count = roster.size()
	var destinations: PackedStringArray = []
	var tokens: Dictionary = {}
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
	mesh.transport = transport
	var game: Match = Match.new()
	game.game = Bridge.ObservedGame.new()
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
			plan.data.peers = [{"player_id": SLOTS[1 - index], "initiate": index == 0}]
	client.session_plan.emit(plan)
	return {"lobby": lobby, "driver": game, "client": client, "mesh": mesh, "transport": transport}


func _play_room(name: String, context: RefCounted) -> void:
	var helper: RefCounted = Example.new()
	var rooms: Array[Dictionary] = [_room(context, 0, name), _room(context, 1, name)]
	var now: int = 0
	var immediate: bool = name != "missing_links"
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
	for _turn: int in 160:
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
		context.equal(not room.transport.direct_sends.is_empty(), name == "ready_mesh", "direct bytes only in the ready mesh control")
		room.lobby.disconnect_room()


# Value: protects=terminal startup disposition; fails_when=a ready route wins on the expiry turn; seam=production lobby and match
func _connection_deadline(context: RefCounted) -> void:
	for offset: int in [-1, 0, 1]:
		var room: Dictionary = _room(context, 0, "missing_links")
		var lobby: Lobby = room.lobby
		lobby.tick(0, 0)
		context.equal(lobby.state, "starting", "rendezvous is waiting for direct readiness")
		room.transport.blocked.clear()
		var initial_polls: int = room.client.polls
		lobby.tick(Lobby.START_TIMEOUT_US + offset, 0)
		context.equal(lobby.state, "playing" if offset < 0 else "failed", "startup deadline wins at offset %d" % offset)
		context.equal(room.client.polls - initial_polls, int(offset < 0), "expired startup skips buffered SDK traffic")
		context.equal(not room.transport.direct_sends.is_empty(), offset < 0, "expired startup never sends a handshake")
		if offset >= 0:
			context.equal(lobby.message.begins_with("Transport connection timed out."), true, "timeout is the terminal cause")
		lobby.disconnect_room()
