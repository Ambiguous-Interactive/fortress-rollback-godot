extends RefCounted

# gdlint: disable=max-returns
const SDK = preload("res://addons/signal_fish/signal_fish_client.gd")
const SDKConfig = preload("res://addons/signal_fish/signal_fish_config.gd")
const Multiplayer = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_multiplayer_peer.gd")
const Connection = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_connection.gd")
const SDKMesh = preload("res://addons/signal_fish/webrtc/sf_webrtc_mesh.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const SocketTransport = preload("res://addons/fortress_rollback/transport/signalfish_websocket_transport.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const DirectTypes = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_types.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const Game = preload("res://webrtc_game.gd")
const Overlap = preload("res://webrtc_drop_overlap.gd")
const Drop = preload("res://addons/fortress_rollback/core/peer_drop_barrier.gd")


static func client_config(endpoint: String) -> SDKConfig:
	var mode: SDKConfig = SDKConfig.new()
	mode.app_id = "fortress-live-webrtc"
	mode.endpoint_url = endpoint
	mode.protocol_version = 3
	mode.supported_transports = PackedStringArray(["relay", "webrtc"])
	mode.supported_topologies = PackedStringArray(["relay", "mesh"])
	mode.game_data_format = "message_pack"
	mode.decode_msgpack_payloads = false
	mode.auto_poll = false
	return mode


func run(host: Node, count: int) -> bool:
	host.membership_frozen = false
	host.tearing_down = false
	host.stage = "connect"
	var client: SDK = SDK.new()
	host.clients.append(client)
	if host.physical.enabled:
		var socket_transport: RefCounted = SocketTransport.create()
		if socket_transport == null:
			host.errors.append("physical_socket_transport")
			return false
		client.set("transport", socket_transport)
	client.protocol_info.connect(
		func(info: RefCounted) -> void:
			host.infos[0] = info,
	)
	client.lobby_state_changed.connect(
		func(_state: int, _players: PackedStringArray, all_ready: bool) -> void:
			host.lobby_ready[0] = all_ready,
	)
	host._observe_client(client)
	if host.repeat_polls_enabled:
		host.generation.observe(client)
	client.room_joined.connect(
		func(info: RefCounted) -> void:
			host.room_infos[0] = info,
	)
	client.game_data_binary_received.connect(
		func(_sender: String, _encoding: int, _bytes: PackedByteArray) -> void:
			host.received_binary += 1,
	)
	var mode: SDKConfig = client_config(host.endpoint)
	if host.physical.relay_only:
		mode.supported_transports = PackedStringArray(["relay"])
		mode.supported_topologies = PackedStringArray(["relay"])
	if client.configure(mode) != OK or client.connect_to_server() != OK:
		return false
	if not await host._wait(
		func() -> bool:
			return client.is_authenticated() and host.infos.size() == 1,
	):
		return false
	host.stage = "room_join"
	var params: SDK.JoinRoomParams = SDK.JoinRoomParams.new()
	params.game_name = "fortress-webrtc-%d" % count
	params.player_name = "player%d" % host.local_index
	params.max_players = count + int(host.repeat_polls_enabled)
	params.supports_authority = false
	if host.local_index != 0:
		if not await host._wait(
			func() -> bool:
				return JavaScriptBridge.eval("window.fortressRoom || ''") != "",
		):
			return false
		params.room_code = JavaScriptBridge.eval("window.fortressRoom")
	if client.join_room(params) != OK:
		return false
	if not await host._wait(
		func() -> bool:
			return not client.get_room_code().is_empty(),
	):
		return false
	JavaScriptBridge.eval("document.body.dataset.fortressRoom = " + JSON.stringify(client.get_room_code()))
	if not await host._wait(
		func() -> bool:
			return client.get_players().size() == count,
	):
		return false
	host.stage = "freeze_membership"
	host.membership_frozen = true
	var roster: PackedStringArray = PackedStringArray()
	for player: RefCounted in host.clients[0].get_players():
		roster.append(player.id)
	var session: PackedByteArray = PackedByteArray()
	session.resize(16)
	session.fill(count)
	if host.physical.enabled:
		session = host.clients[0].get_room_id().replace("-", "").hex_decode()
	for index: int in host.clients.size():
		var profile: T.Config = T.Config.new()
		profile.player_count = count
		var membership: Membership = Membership.new()
		var incarnation: PackedByteArray = PackedByteArray([host.local_index + 1, 0, 0, 0, 0, 0, 0, 0])
		if membership.configure(host.clients[index].get_player_id(), roster, session, incarnation, profile) != OK:
			return false
		host.memberships.append(membership)
		var mesh: SDKMesh = SDKMesh.new()
		mesh.pair_recovery_enabled = host.restore_pair
		mesh.multiplayer_peer_factory = Multiplayer.create
		mesh.peer_connection_factory = raw_connection if JavaScriptBridge.eval("window.fortressDefaultFactory || false") else Connection.create
		host.meshes.append(mesh)
		var adapter: Adapter = PollAdapter.new(host.observe_repeat_input) if host.repeat_polls_enabled and host.local_index == 1 else Adapter.new()
		host.adapters.append(adapter)
		if adapter.attach(host.clients[index], mesh, membership) != OK:
			return false
	host.stage = "ready"
	for sdk_client: SDK in host.clients:
		if sdk_client.set_ready() != OK:
			return false
	if not await host._wait(
		func() -> bool:
			for index: int in host.clients.size():
				if not host.lobby_ready.get(index, false):
					return false
			return true,
	):
		return false
	host.stage = "start_game"
	if host.local_index == 0 and host.clients[0].start_game() != OK:
		return false
	if not await host._wait(
		func() -> bool:
			for adapter: Adapter in host.adapters:
				if adapter.status().route != ("relay" if host.physical.relay_only else "mesh"):
					return false
			return true,
	):
		return false
	if not host.physical.relay_only and not await _connect_mesh(host, count):
		return false
	host.stage = "configure_rollback"
	var observe_donor_history: bool = bool(JavaScriptBridge.eval("window.fortressDropMissing && !window.fortressDropHistoryLost"))
	for index: int in host.clients.size():
		var config: Config = Config.new()
		config.player_count = count
		config.sync_test = false
		config.check_distance = 0
		config.max_snapshot_bytes = 4 + 4 * count
		if (host.mixed_enabled and not host.physical.enabled) or observe_donor_history:
			config.replay_max_frames = host.frame_count
			config.diagnostic_version = "fortress-webrtc-integer-v1"
			config.diagnostic_seed = "0"
		config.storage_budget_bytes = 1048576
		var game: Game = (
			host.timed_game
			if host.timed_game != null
			else Game.new(count, JavaScriptBridge.eval("window.fortressCorrupt || false"), 8 if observe_donor_history else 0)
		)
		host.games.append(game)
		var peer: Peer = Peer.new()
		host.peers.append(peer)
		var handshake: H.Options = H.Options.new()
		handshake.roundtrips = 1
		var lifecycle: L.Options = L.Options.new()
		lifecycle.enabled = host.drop_enabled or not host.ice.mode.is_empty()
		if host.drop_enabled:
			lifecycle.disconnect_behavior = L.Disconnect.CONTINUE
			lifecycle.disconnect_notify_us = 2000000
			lifecycle.disconnect_timeout_us = 5000000
			lifecycle.drop_barrier_timeout_us = 4000000
		var configured: int = host.memberships[index].configure_peer(peer, config, game, handshake, I.Options.new(), lifecycle)
		if configured != I.Code.OK:
			host.errors.append("configure_peer_%d" % configured)
			return false
		var tokens: Array[PackedByteArray] = []
		for remote: int in count - 1:
			tokens.append(host._next_token())
		host._reset_transport_clock()
		var begun: int = peer.begin(0, tokens)
		if begun != I.Code.OK:
			host.errors.append("begin_%d" % begun)
			return false
		if host.physical.relay_only:
			continue
		var control_drop: bool = bool(JavaScriptBridge.eval("window.fortressDropMissing || false")) \
				or bool(JavaScriptBridge.eval("window.fortressDropCommit || false"))
		var direct: Direct = DropDirect.new() if control_drop else Direct.new()
		if host.drop_overlap:
			direct = Overlap.new()
		host.transports.append(direct)
		var options: Direct.Options = host._direct_options()
		var connected_code: int = direct.configure(host.meshes[index], host.memberships[index], host.adapters[index], peer, options)
		if connected_code != 0:
			host.errors.append("configure_direct_%d" % connected_code)
			return false
	if host.mixed_enabled and not host.mixed.configure(host, mode):
		return false
	return true


func _connect_mesh(host: Node, count: int) -> bool:
	host.stage = "connect_mesh"
	if not await host._wait(
		func() -> bool:
			var mp: Object = host.meshes[0].get_multiplayer_peer()
			if mp == null:
				return false
			mp.call("poll")
			var connected: Dictionary = mp.call("get_peers")
			if connected.size() != count - 1:
				return false
			for info: Dictionary in connected.values():
				if not info.get("connected", false):
					return false
			return true,
	):
		return false
	var observed: Dictionary = host.meshes[0].get_multiplayer_peer().call("get_peers")
	for connection: Dictionary in observed.values():
		for channel: Object in connection.channels:
			print(
				"GODOT_CHANNEL ",
				JSON.stringify(
					{
						"label": channel.call("get_label"),
						"ordered": channel.call("is_ordered"),
						"life": channel.call("get_max_packet_life_time"),
						"retransmits": channel.call("get_max_retransmits"),
						"max_packet_size_method": channel.has_method("get_max_packet_size"),
					}
				),
			)
	return true


class PollAdapter:
	extends Adapter

	var _observe: Callable


	func _init(observe: Callable) -> void:
		_observe = observe


	func receive_mesh(peer: Peer, packet: PackedByteArray, attributed_peer_id: int, now_us: int, next_token: Variant = null) -> int:
		var code: int = super.receive_mesh(peer, packet, attributed_peer_id, now_us, next_token)
		_observe.call(attributed_peer_id, packet, code)
		return code


class DropDirect:
	extends Direct

	## The missing-history witness withholds only the departing slot's original
	## input rows on one selected link. Every other packet keeps the production
	## transport path.
	var _witness_peer: Peer
	var _clock: int = 0
	var _history_sender: String
	var _held_history: PackedByteArray = PackedByteArray()
	var _held_sender: String
	var _held_token: Variant = null # The core receive token is nullable.
	var _history_armed: bool = false
	var _observe_history: bool = false
	var _drop_identity: PackedByteArray = PackedByteArray()
	var _drop_slot: int = -1
	var _drop_from: int = -1
	var _drop_through: int = -1
	var _unsupported: int = 0
	var _overlaps: int = 0
	var _frames: Dictionary = { }
	var _history_remaining: int = 0
	var _history_dropped: int = 0
	var _history_resends: int = 0
	var _history_drop_chunk: int = -1
	var _history_drop_operation: int = -1
	var _history_drop_count: int = 0
	var _history_drop_counts: Array[int] = []
	var _commit_remaining: int = 0
	var _commit_dropped: int = 0
	var _commit_batch_duplicates: int = 0
	var _commit_resends: int = 0
	var _commit_operation: int = -1
	var _commit_phase: int = 0
	var _commit_cut: int = -1
	var _commit_digest: int = 0
	var _commit_slot: int = -1
	var _commit_destination: PackedByteArray = PackedByteArray()
	var _commit_first: String = ""
	var _commit_retry: String = ""
	var _commit_dropped_us: int = -1
	var _commit_retry_us: int = -1
	var _commit_retry_slot: int = -1


	func configure(mesh: Object, membership: Membership, adapter: Adapter, peer: Peer, options: DirectTypes.Options = null) -> int:
		_witness_peer = peer
		_observe_history = bool(JavaScriptBridge.eval("window.fortressDropMissing && !window.fortressDropHistoryLost"))
		if _observe_history:
			return configure_packet_receiver(mesh, membership, adapter, _receive_history_boundary, options)
		return super.configure(mesh, membership, adapter, peer, options)


	func arm_history_receive(sender: String) -> void:
		_history_sender = sender
		_history_armed = true


	func held_history() -> PackedByteArray:
		return _held_history.duplicate()


	func release_history(now_us: int) -> int:
		_history_armed = false
		var code: int = _dispatch_packet(_held_sender, _held_history, now_us, _held_token)
		_held_token = null
		return code


	func _receive_history_boundary(sender: String, bytes: PackedByteArray) -> int:
		if (
			_history_armed and sender == _history_sender and bytes.size() >= 46 \
					and bytes[6] == T.Kind.DROP_BARRIER
			and bytes[44] == Drop.Phase.BACKFILL and bytes[45] == Drop.Stage.HISTORY
		):
			if _held_history.is_empty():
				_held_history = bytes
				_held_sender = sender
				_held_token = _token.duplicate() if _token is PackedByteArray else null
			return I.Code.OK
		return _dispatch_packet(sender, bytes, _clock, _token)


	# The adapter accepts either an owned handshake token or null.
	func _dispatch_packet(sender: String, bytes: PackedByteArray, now_us: int, token: Variant) -> int:
		return _adapter.receive_mesh(_witness_peer, bytes, Membership.uuid_to_peer_id(sender), now_us, token)


	func arm_drop(identity: PackedByteArray, from_frame: int, through_frame: int, slot: int) -> void:
		_drop_identity = identity.duplicate()
		_drop_from = from_frame
		_drop_through = through_frame
		_drop_slot = slot


	## Withhold the first retained-history chunks this page sends, so the
	## recipient must retry before it can install the missing rows. Only the
	## selected donor sends history, so arming both survivors is safe.
	func arm_history_drop(count: int) -> void:
		_history_remaining = count


	## Withhold the first commit or commit acknowledgement this page sends.
	func arm_commit_drop(count: int) -> void:
		_commit_remaining = count


	func poll(now_us: int, next_token_factory: Callable = Callable()) -> DirectTypes.Result:
		_clock = now_us
		_withhold_missing_inputs()
		_withhold_history()
		var retries: Array[Dictionary] = _withhold_commit(now_us)
		var result: DirectTypes.Result = super.poll(now_us, next_token_factory)
		_record_sent_commit_retries(retries, result.sent, now_us)
		return result


	func drop_report(include_destination: bool = false) -> Dictionary:
		var frames: Array[int] = []
		for frame: int in _frames.keys():
			frames.append(frame)
		frames.sort()
		var result: Dictionary = {
			"dropped": frames.size(),
			"from": _drop_from,
			"through": _drop_through,
			"frames": frames,
			"overlaps": _overlaps,
			"slot": _drop_slot,
			"unsupported": _unsupported,
		}
		if include_destination:
			result["destination"] = _drop_identity.hex_encode()
		return result


	func history_report() -> Dictionary:
		return {
			"dropped": _history_dropped,
			"resends": _history_resends,
			"chunk": _history_drop_chunk,
			"operation": _history_drop_operation,
			"count": _history_drop_count,
			"chunks": _history_drop_counts.duplicate(),
		}


	## The withheld commit or acknowledgement and its first retry on this link.
	func commit_report() -> Dictionary:
		return {
			"dropped": _commit_dropped,
			"batch_duplicates": _commit_batch_duplicates,
			"resends": _commit_resends,
			"operation": _commit_operation,
			"cut": _commit_cut,
			"digest": _commit_digest,
			"slot": _commit_slot,
			"retry_slot": _commit_retry_slot,
			"first": _commit_first,
			"retry": _commit_retry,
			"delay_us": _commit_retry_us - _commit_dropped_us if _commit_retry_us >= 0 and _commit_dropped_us >= 0 else -1,
		}


	## Count retries of the withheld phase only when the channel accepts the send.
	func _withhold_commit(now_us: int) -> Array[Dictionary]:
		var retries: Array[Dictionary] = []
		if _membership == null or (_commit_remaining <= 0 and _commit_dropped == 0):
			return retries
		var limits: T.Limits = T.Limits.new()
		limits.player_count = _membership.roster().size()
		limits.max_packet_bytes = 65536
		var kept: Array[Peer.Packet] = []
		for packet: Peer.Packet in _pending:
			if packet == null or packet.bytes.size() < 4:
				kept.append(packet)
				continue
			var decoded: T.Result = Codec.decode(packet.bytes, limits)
			if decoded.code != T.Code.OK or decoded.message.kind != T.Kind.DROP_BARRIER:
				kept.append(packet)
				continue
			var phase: int = decoded.message.phase
			if phase != Drop.Phase.COMMIT and (phase != Drop.Phase.REPORT or decoded.message.stage != Drop.Stage.COMMITTED):
				kept.append(packet)
				continue
			var destination_slot: int = _membership.slot(_membership.uuid_for_peer_id(packet.to.decode_u32(0)))
			var packet_hex: String = packet.bytes.hex_encode()
			if _commit_remaining > 0:
				_commit_remaining -= 1
				_commit_dropped += 1
				_commit_operation = int(decoded.message.operation)
				_commit_phase = phase
				_commit_cut = int(decoded.message.cut)
				_commit_digest = int(decoded.message.cut_digest)
				_commit_slot = destination_slot
				_commit_destination = packet.to.duplicate()
				_commit_first = packet_hex
				_commit_dropped_us = now_us
				_pending_bytes = maxi(0, _pending_bytes - packet.bytes.size())
				continue
			if phase == _commit_phase and int(decoded.message.operation) == _commit_operation:
				# Keep exact copies at the same clock sample in the withheld batch.
				if now_us == _commit_dropped_us and packet.to == _commit_destination and packet_hex == _commit_first:
					_commit_batch_duplicates += 1
					_pending_bytes = maxi(0, _pending_bytes - packet.bytes.size())
					continue
				retries.append({ "index": kept.size(), "bytes": packet_hex, "slot": destination_slot })
			kept.append(packet)
		_pending = kept
		return retries


	## Count a retry only after the poll sent its queue position. A refused packet
	## stays queued, so a later poll counts it once at its actual send time.
	func _record_sent_commit_retries(retries: Array[Dictionary], sent: int, now_us: int) -> void:
		for retry: Dictionary in retries:
			if int(retry["index"]) >= sent:
				break
			_commit_resends += 1
			if _commit_retry.is_empty():
				_commit_retry = str(retry["bytes"])
				_commit_retry_us = now_us
				_commit_retry_slot = int(retry["slot"])


	func _withhold_history() -> void:
		if _membership == null or (_history_remaining <= 0 and _history_dropped == 0):
			return
		var limits: T.Limits = T.Limits.new()
		limits.player_count = _membership.roster().size()
		limits.max_packet_bytes = 65536
		var kept: Array[Peer.Packet] = []
		for packet: Peer.Packet in _pending:
			if packet == null or packet.bytes.size() < 4:
				kept.append(packet)
				continue
			var decoded: T.Result = Codec.decode(packet.bytes, limits)
			if (
				decoded.code != T.Code.OK or decoded.message.kind != T.Kind.DROP_BARRIER \
						or decoded.message.phase != Drop.Phase.BACKFILL
				or decoded.message.stage != Drop.Stage.HISTORY
			):
				kept.append(packet)
				continue
			if _history_remaining > 0:
				_history_remaining -= 1
				_history_dropped += 1
				if _observe_history and _history_dropped == 1:
					JavaScriptBridge.eval("document.body.dataset.fortressDonorFirstHistory = " + JSON.stringify(packet.bytes.hex_encode()))
				_history_drop_chunk = int(decoded.message.chunk_index)
				_history_drop_operation = int(decoded.message.operation)
				_history_drop_count = int(decoded.message.chunk_count)
				while _history_drop_counts.size() <= _history_drop_chunk:
					_history_drop_counts.append(0)
				_history_drop_counts[_history_drop_chunk] += 1
				_pending_bytes = maxi(0, _pending_bytes - packet.bytes.size())
				continue
			if _history_dropped > 0 and int(decoded.message.chunk_index) == 0 \
					and int(decoded.message.operation) == _history_drop_operation:
				# The donor restarted the same operation's journal after the
				# withheld chunk, so the receiver cannot have installed the
				# interval before this retry.
				_history_resends += 1
			kept.append(packet)
		_pending = kept


	func _withhold_missing_inputs() -> void:
		if _drop_identity.is_empty() or _membership == null or _witness_peer == null:
			return
		var current: int = _witness_peer.status().current_frame - 1
		if current < _drop_from or current > _drop_through:
			return
		var limits: T.Limits = T.Limits.new()
		limits.player_count = _membership.roster().size()
		limits.max_packet_bytes = 65536
		var kept: Array[Peer.Packet] = []
		for packet: Peer.Packet in _pending:
			if packet == null or packet.bytes.size() < 4 or _destination(packet) != _drop_identity:
				kept.append(packet)
				continue
			var decoded: T.Result = Codec.decode(packet.bytes, limits)
			if decoded.code != T.Code.OK or decoded.message.kind != T.Kind.INPUT:
				kept.append(packet)
				continue
			if decoded.message.players.size() != 1 or decoded.message.players[0] != _drop_slot:
				_unsupported += 1
				kept.append(packet)
				continue
			var start: int = decoded.message.start_frame
			var last: int = start + decoded.message.frame_count - 1
			if start > _drop_through or last < _drop_from:
				kept.append(packet)
				continue
			var pieces: Array[Peer.Packet] = _trim_input(packet, decoded.message, limits)
			for frame: int in range(maxi(start, _drop_from), mini(last, _drop_through) + 1):
				_frames[frame] = true
			for piece: Peer.Packet in pieces:
				kept.append(piece)
				_pending_bytes += piece.bytes.size()
			_pending_bytes = maxi(0, _pending_bytes - packet.bytes.size())
		_pending = kept


	func _trim_input(packet: Peer.Packet, message: T.Message, limits: T.Limits) -> Array[Peer.Packet]:
		var result: Array[Peer.Packet] = []
		var count: int = message.frame_count
		var slots: int = message.players.size()
		if count < 1 or slots < 1 or message.data.size() % (count * slots) != 0:
			_overlaps += 1
			var fallback: Array[Peer.Packet] = []
			fallback.append(packet)
			return fallback
		var width: int = message.data.size() / (count * slots)
		limits.input_width = width
		var start: int = message.start_frame
		var run_start: int = -1
		var run_end: int = -1
		for offset: int in range(count):
			var frame: int = start + offset
			if frame >= _drop_from and frame <= _drop_through:
				if run_start >= 0:
					var piece: Peer.Packet = _segment(packet, message, limits, run_start, run_end)
					if piece != null:
						result.append(piece)
				run_start = -1
				continue
			if run_start < 0:
				run_start = frame
			run_end = frame
		if run_start >= 0:
			var piece: Peer.Packet = _segment(packet, message, limits, run_start, run_end)
			if piece != null:
				result.append(piece)
		return result


	func _segment(packet: Peer.Packet, message: T.Message, limits: T.Limits, start: int, last: int) -> Peer.Packet:
		var piece: T.Message = T.Message.new()
		piece.kind = T.Kind.INPUT
		piece.session_id = message.session_id.duplicate()
		piece.sender_id = message.sender_id.duplicate()
		piece.connection_id = message.connection_id.duplicate()
		piece.start_frame = start
		piece.ack_frame = message.ack_frame
		piece.frame_count = last - start + 1
		piece.players = message.players.duplicate()
		for status: T.Status in message.statuses:
			piece.statuses.append(status)
		var width: int = message.data.size() / (message.frame_count * message.players.size())
		var offset: int = (start - message.start_frame) * message.players.size() * width
		piece.data = message.data.slice(offset, offset + piece.frame_count * message.players.size() * width)
		var encoded: T.Result = Codec.encode(piece, limits)
		if encoded.code != T.Code.OK:
			_overlaps += 1
			return null
		return Peer.Packet.new(packet.to, encoded.bytes)


	func _destination(packet: Peer.Packet) -> PackedByteArray:
		return _membership.identity(_membership.uuid_for_peer_id(packet.to.decode_u32(0)))


static func raw_connection() -> WebRTCPeerConnection:
	return RawConnection.new(WebRTCPeerConnection.new())


class RawConnection:
	extends Connection

	func _create_data_channel(label: String, config: Dictionary) -> WebRTCDataChannel:
		# Isolate the channel-option control while retaining production ICE identity and cleanup.
		return _inner.create_data_channel(label, config)


static func publish_progress(host: Node) -> void:
	if host.peers.is_empty():
		return
	var peer: Peer = host.peers[0]
	var received: Array[int] = []
	var acked: Array[int] = []
	for endpoint_status: Dictionary in peer.network_status().peers.values():
		received.append(endpoint_status.last_received_frame)
		acked.append(endpoint_status.last_acked_frame)
	var progress: Dictionary = { "received": received, "acked": acked, "confirmed": peer.status().confirmed_frame }
	JavaScriptBridge.eval("document.body.dataset.fortressProgress = " + JSON.stringify(JSON.stringify(progress)))
