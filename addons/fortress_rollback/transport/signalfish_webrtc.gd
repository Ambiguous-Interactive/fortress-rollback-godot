class_name FortressSignalFishWebRTC
extends RefCounted

const Types = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_types.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const QualityKind = preload("res://addons/fortress_rollback/protocol/protocol_types.gd").Kind # gdlint-ignore constant-name
const QualityCodec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const Code = Types.Code # gdlint-ignore constant-name
const Options = Types.Options # gdlint-ignore constant-name
const Result = Types.Result # gdlint-ignore constant-name

var _mesh: WeakRef = null
var _transport: WeakRef = null
var _membership: Membership
var _adapter: Adapter
var _peer: Peer
var _receive_packet: Callable
var _options: Types.Options
var _generation: String = ""
var _revision: int = -1
var _pending: Array[Peer.Packet] = []
var _pending_bytes: int = 0
var _probe_tail: int = 0
var _receive_drained: bool = false
var _incoming: PackedByteArray = PackedByteArray()
var _incoming_reply: PackedByteArray = PackedByteArray()
var _incoming_reply_channel: int = 0
var _source: int = 0
# Variant is the peer protocol's nullable next-round handshake token.
var _token: Variant = null
var _token_ready: bool = false
var _failure: int = Code.OK
var _busy: bool = false
var _detach_requested: bool = false
var _rejected: int = 0
# Packets taken off the socket, refused ones included. A refused packet is still traffic.
var _consumed: int = 0
# Last poll's traffic and sends, so a caller can tell an idle transport from a busy one.
var _activity: int = 0
var _sent: int = 0
var _refused_destination: PackedByteArray = PackedByteArray()
var _last_received_us: Dictionary = { }
var _sent_channels: Dictionary = { }
var _quality_replies: Dictionary = { }


## Exclusive PacketPeer consumer: never assign this mesh peer to MultiplayerAPI.
## Configure after its accepted mesh plan; a changed plan requires a new lifetime.
func configure(mesh: Object, membership: Membership, adapter: Adapter, peer: Peer, options: Types.Options = null) -> int:
	return _configure(mesh, membership, adapter, peer, options, Callable())


## The receiver accepts (sender_uuid, owned_bytes) and returns an I.Code.
func configure_packet_receiver(mesh: Object, membership: Membership, adapter: Adapter, receive_packet: Callable, options: Types.Options = null) -> int:
	return _configure(mesh, membership, adapter, null, options, receive_packet)


func _configure(mesh: Object, membership: Membership, adapter: Adapter, peer: Peer, options: Types.Options, receive_packet: Callable) -> int:
	if _mesh != null or _busy:
		return Code.WRONG_STATE
	if mesh == null or membership == null or adapter == null or not mesh.has_method("get_multiplayer_peer"):
		return Code.INVALID_ARGUMENT
	if (peer != null) == receive_packet.is_valid():
		return Code.INVALID_ARGUMENT
	var controls: Types.Options = Types.Options.new() if options == null else options
	if not Types.valid_options(controls) or membership.handshake_message() == null:
		return Code.INVALID_ARGUMENT
	var state: Dictionary = adapter.status()
	if state.route != "mesh":
		return Code.WRONG_STATE
	var transport: Object = mesh.call("get_multiplayer_peer")
	if transport == null:
		return Code.WRONG_STATE
	for method: String in [
		"poll",
		"get_connection_status",
		"get_unique_id",
		"has_peer",
		"get_peer",
		"get_packet_peer",
		"get_packet_channel",
		"get_packet_mode",
		"get_available_packet_count",
		"get_packet",
		"get_packet_error",
		"set_target_peer",
		"set_transfer_mode",
		"set_transfer_channel",
		"put_packet",
	]:
		if not transport.has_method(method):
			return Code.INVALID_ARGUMENT
	if transport.call("get_connection_status") != MultiplayerPeer.CONNECTION_CONNECTED:
		return Code.WRONG_STATE
	if transport.call("get_unique_id") != Membership.uuid_to_peer_id(membership.local_uuid()):
		return Code.WRONG_SOURCE
	_mesh = weakref(mesh)
	_transport = weakref(transport)
	_membership = membership
	_adapter = adapter
	_peer = peer
	_receive_packet = receive_packet
	_options = Types.copy_options(controls)
	_generation = state.generation
	_revision = state.lifetime_revision
	return Code.OK


## Atomic ownership: caller retains the entire drained batch until OK.
## TOO_LARGE means the batch cannot fit even when the queue is empty.
func enqueue_batch(packets: Array[Peer.Packet]) -> int:
	if _busy or _probe_tail > 0:
		return Code.WRONG_STATE
	var gate: int = _gate()
	if gate != Code.OK:
		return gate
	if packets.size() > _options.max_pending_packets:
		return Code.TOO_LARGE
	var needed: int = 0
	var destinations: Array[int] = []
	for packet: Peer.Packet in packets:
		if packet == null or packet.bytes.is_empty():
			return Code.INVALID_ARGUMENT
		if packet.bytes.size() > _options.max_packet_bytes:
			return Code.TOO_LARGE
		needed += packet.bytes.size()
		if needed > _options.max_pending_bytes:
			return Code.TOO_LARGE
		var uuid: String = _membership.uuid_for_remote_identity(packet.to)
		if uuid.is_empty():
			return Code.WRONG_SOURCE
		destinations.append(Membership.uuid_to_peer_id(uuid))
	if packets.size() > _options.max_pending_packets - _pending.size() or needed > _options.max_pending_bytes - _pending_bytes:
		return Code.BACKPRESSURE
	for index: int in packets.size():
		_pending.append(Peer.Packet.new(PackedByteArray(), packets[index].bytes.duplicate()))
		# Packet destination bytes store a private fixed-width Godot peer ID.
		_pending.back().to.resize(4)
		_pending.back().to.encode_u32(0, destinations[index])
	_pending_bytes += needed
	return Code.OK


## Append optional controls after ordinary output. Unsent probes expire at reclaim.
func enqueue_probe_batch(packets: Array[Peer.Packet]) -> int:
	var code: int = enqueue_batch(packets)
	if code == Code.OK:
		_probe_tail = packets.size()
	return code


## SDK mesh.poll handles signaling; this pumps the actual MultiplayerPeer once.
## Work and socket backlog are independently bounded; refusal retains each FIFO head.
func poll(now_us: int, next_token_factory: Callable = Callable()) -> Types.Result:
	_receive_drained = false
	if _busy or now_us < 0:
		return Types.Result.new(Code.INVALID_ARGUMENT)
	_refused_destination.clear()
	_sent_channels.clear()
	_quality_replies.clear()
	var gate: int = _gate()
	if gate != Code.OK:
		return Types.Result.new(gate)
	_busy = true
	var transport: Object = _transport.get_ref()
	transport.call("poll")
	var result: Types.Result = Types.Result.new(_gate())
	var consumed: int = _consumed
	if result.code == Code.OK:
		_receive(transport, now_us, next_token_factory, result)
	result.activity = _consumed - consumed
	var receive_pressure: bool = result.code == Code.BACKPRESSURE
	if result.code in [Code.OK, Code.BACKPRESSURE]:
		for _index: int in mini(_options.max_sends_per_poll, _pending.size()):
			result.code = _gate()
			if result.code != Code.OK:
				break
			var packet: Peer.Packet = _pending[0]
			var probe: bool = _pending.size() == _probe_tail
			var destination: int = packet.to.decode_u32(0)
			var entry: Dictionary = _peer_entry(transport, destination)
			var channel: Object = _gameplay_channel(entry)
			var readiness: int = _channel_gate(entry, channel, packet.bytes.size())
			var channel_id: int = channel.get_instance_id() if is_instance_valid(channel) else 0
			result.code = _gate()
			if result.code != Code.OK:
				break
			if readiness != Code.OK:
				if not probe:
					result.code = readiness
					_refused_destination = _membership.identity(_membership.uuid_for_peer_id(destination))
				break
			transport.call("set_target_peer", destination)
			transport.call("set_transfer_mode", MultiplayerPeer.TRANSFER_MODE_UNRELIABLE)
			transport.call("set_transfer_channel", 0)
			result.code = _gate()
			if result.code != Code.OK:
				break
			var code: Error = transport.call("put_packet", packet.bytes.duplicate())
			if code != OK:
				if not probe:
					_refused_destination = _membership.identity(_membership.uuid_for_peer_id(destination))
					result.code = Code.BACKPRESSURE if code == ERR_BUSY else Code.SDK_FAILURE
					if code != ERR_BUSY:
						_failure = result.code
				break
			_pending_bytes -= packet.bytes.size()
			_pending.pop_front()
			if probe:
				_probe_tail -= 1
			_sent_channels[_membership.uuid_for_peer_id(destination)] = channel_id
			result.sent += 1
	if receive_pressure and result.code == Code.OK:
		result.code = Code.BACKPRESSURE
	_activity = result.activity
	_sent = result.sent
	_busy = false
	if _detach_requested:
		result.code = Code.WRONG_STATE
		detach()
	return result


## True when the last poll took nothing off the socket, sent nothing and holds no queued work.
## A refused packet still counts as traffic, so valid work queued behind it is never left queued.
func idle() -> bool:
	return _activity == 0 and _sent == 0 and _pending.is_empty() and _incoming.is_empty()


func _receive(transport: Object, now_us: int, factory: Callable, result: Types.Result) -> void:
	for _index: int in _options.max_receives_per_poll:
		result.code = _gate()
		if result.code != Code.OK:
			return
		if _incoming.is_empty():
			if transport.call("get_available_packet_count") <= 0:
				_receive_drained = true
				return
			# Engine attribution addresses the NEXT packet, so capture before get_packet advances it.
			_source = transport.call("get_packet_peer")
			var channel: int = transport.call("get_packet_channel")
			var mode: int = transport.call("get_packet_mode")
			_incoming = transport.call("get_packet")
			_incoming = _incoming.duplicate()
			_consumed += 1
			var packet_error: int = transport.call("get_packet_error")
			result.code = _gate()
			if result.code != Code.OK:
				return
			var uuid: String = _membership.uuid_for_peer_id(_source)
			if packet_error != OK:
				if packet_error == ERR_UNAVAILABLE and _incoming.is_empty() and not uuid.is_empty() and uuid != _membership.local_uuid():
					var source_present: bool = transport.call("has_peer", _source)
					result.code = _gate()
					if result.code != Code.OK:
						return
					# Godot repairs its cached receive cursor when the selected peer was removed.
					if not source_present:
						continue
				_failure = Code.SDK_FAILURE
				result.code = _failure
				return
			if (
				uuid.is_empty() or uuid == _membership.local_uuid() or channel != 0 or mode != MultiplayerPeer.TRANSFER_MODE_UNRELIABLE \
						or _incoming.is_empty()
				or _incoming.size() > _options.max_packet_bytes
			):
				_rejected += 1
				_incoming.clear()
				continue
			_incoming_reply = QualityCodec.quality_token(_incoming, QualityKind.QUALITY_REPLY) if _peer != null else PackedByteArray()
			# Retain the channel that supplied these bytes across receive backpressure.
			_incoming_reply_channel = channel_instance_id(uuid) if not _incoming_reply.is_empty() else 0
			result.code = _gate()
			if result.code != Code.OK:
				return
		if _peer != null and not _token_ready:
			var candidate: Variant = factory.call(_membership.uuid_for_peer_id(_source)) if factory.is_valid() else null
			result.code = _gate()
			if result.code != Code.OK:
				return
			if candidate != null and (not candidate is PackedByteArray or candidate.size() != 16):
				_token = null
				_failure = Code.INVALID_ARGUMENT
				result.code = _failure
				return
			_token = candidate.duplicate() if candidate is PackedByteArray else null
			_token_ready = true
		if _peer != null:
			result.peer_code = _adapter.receive_mesh(_peer, _incoming.duplicate(), _source, now_us, _token)
		else:
			result.peer_code = _receive_packet.call(_membership.uuid_for_peer_id(_source), _incoming.duplicate())
			result.code = _gate()
			if result.code != Code.OK:
				return
		if result.peer_code in [I.Code.WRONG_SOURCE, I.Code.WRONG_CONNECTION]:
			_rejected += 1
			_incoming.clear()
			_token = null
			_token_ready = false
			continue
		if result.peer_code != I.Code.OK:
			if result.peer_code == I.Code.BACKPRESSURE and (_peer == null or _peer.status().lifecycle == S.Lifecycle.RUNNING):
				result.code = Code.BACKPRESSURE
			else:
				_failure = Code.PEER_FAILURE
				result.code = _failure
			return
		var sender: String = _membership.uuid_for_peer_id(_source)
		_last_received_us[sender] = now_us
		if _incoming_reply_channel != 0:
			if not _quality_replies.has(sender):
				_quality_replies[sender] = []
			_quality_replies[sender].append([_incoming_reply_channel, _incoming_reply])
		_incoming.clear()
		_token = null
		_token_ready = false
		result.received += 1
	if _incoming.is_empty() and transport.call("get_available_packet_count") <= 0:
		_receive_drained = true


func _peer_entry(transport: Object, destination: int) -> Dictionary:
	return transport.call("get_peer", destination) if transport.call("has_peer", destination) else { }


func _gameplay_channel(entry: Dictionary) -> Object:
	# Engine channel zero selects array index 2 (SCTP id 3) for UNRELIABLE.
	if not entry.get("channels") is Array or entry.channels.size() < 3 or not entry.channels[2] is Object:
		return null
	return entry.channels[2]


func _channel_gate(entry: Dictionary, channel: Object, size: int) -> int:
	if not entry.get("connected", false):
		return Code.BACKPRESSURE
	for method: String in ["get_ready_state", "is_ordered", "get_buffered_amount", "get_max_packet_life_time"]:
		if not is_instance_valid(channel) or not channel.has_method(method):
			return Code.INCOMPATIBLE_MODE
	if channel.call("get_ready_state") != WebRTCDataChannel.STATE_OPEN:
		return Code.BACKPRESSURE
	if channel.call("is_ordered") or channel.get("write_mode") != WebRTCDataChannel.WRITE_MODE_BINARY \
			or channel.call("get_max_packet_life_time") != 1:
		return Code.INCOMPATIBLE_MODE
	var buffered: int = channel.call("get_buffered_amount")
	return Code.BACKPRESSURE if buffered < 0 or buffered > _options.max_socket_buffered_bytes - size else Code.OK


func _gate() -> int:
	if _mesh == null:
		return Code.WRONG_STATE
	if _failure != Code.OK:
		return _failure
	var mesh: Object = _mesh.get_ref()
	var transport: Object = _transport.get_ref()
	var state: Dictionary = _adapter.status()
	if not is_instance_valid(mesh) or not is_instance_valid(transport) or state.route != "mesh" or state.generation != _generation or state.lifetime_revision != _revision:
		_failure = Code.WRONG_STATE
	elif mesh.call("get_multiplayer_peer") != transport or transport.call("get_connection_status") != MultiplayerPeer.CONNECTION_CONNECTED \
			or transport.call("get_unique_id") != Membership.uuid_to_peer_id(_membership.local_uuid()):
		_failure = Code.WRONG_STATE
	elif _peer == null and not _receive_packet.is_valid():
		_failure = Code.WRONG_STATE
	return _failure


func status() -> Dictionary:
	return {
		"code": _gate(),
		"pending_packets": _pending.size(),
		"pending_bytes": _pending_bytes,
		"received_packets": 0 if _incoming.is_empty() else 1,
		"received_bytes": _incoming.size(),
		"rejected": _rejected,
	}


func detach() -> void:
	if _busy:
		_detach_requested = true
		_failure = Code.WRONG_STATE
		return
	_mesh = null
	_transport = null
	_membership = null
	_adapter = null
	_peer = null
	_receive_packet = Callable()
	_pending.clear()
	_pending_bytes = 0
	_probe_tail = 0
	_incoming.clear()
	_incoming_reply.clear()
	_incoming_reply_channel = 0
	_token = null
	_token_ready = false
	_generation = ""
	_revision = -1
	_failure = Code.OK
	_detach_requested = false
	_consumed = 0
	_activity = 0
	_sent = 0
	_refused_destination.clear()
	_last_received_us.clear()
	_sent_channels.clear()
	_quality_replies.clear()
	_receive_drained = false


## Return unsent packets to their owner, including after a transport lifetime ends.
## This does not authorize their transmission on a replacement direct transport.
func reclaim_pending() -> Array[Peer.Packet]:
	var packets: Array[Peer.Packet] = []
	if _busy or _membership == null:
		return packets
	for index: int in _pending.size() - _probe_tail:
		var packet: Peer.Packet = _pending[index]
		var uuid: String = _membership.uuid_for_peer_id(packet.to.decode_u32(0))
		packets.append(Peer.Packet.new(_membership.identity(uuid), packet.bytes.duplicate()))
	_pending.clear()
	_pending_bytes = 0
	_probe_tail = 0
	return packets


func send_readiness(identity: PackedByteArray, size: int) -> int:
	if size < 1:
		return Code.INVALID_ARGUMENT
	if _options != null and size > _options.max_packet_bytes:
		return Code.TOO_LARGE
	var gate: int = _gate()
	if gate != Code.OK:
		return gate
	var uuid: String = _membership.uuid_for_remote_identity(identity)
	if uuid.is_empty():
		return Code.WRONG_SOURCE
	var entry: Dictionary = _peer_entry(_transport.get_ref(), Membership.uuid_to_peer_id(uuid))
	var readiness: int = _channel_gate(entry, _gameplay_channel(entry), size)
	gate = _gate()
	return readiness if gate == Code.OK else gate


func matches_session(membership: Membership, adapter: Adapter, peer: Peer) -> bool:
	return peer != null and _peer == peer and _membership == membership and _adapter == adapter and _mesh != null


func matches_packet_receiver(membership: Membership, adapter: Adapter, receive_packet: Callable) -> bool:
	return _peer == null and _receive_packet == receive_packet and _membership == membership and _adapter == adapter and _mesh != null


func packet_limit() -> int:
	return 0 if _options == null else _options.max_packet_bytes


func last_received_us(uuid: String) -> int:
	return _last_received_us.get(uuid, -1)


## True while a received packet is retained as the head of the receive path.
## The socket is not read at all in this state, so no peer's silence is observable.
func receive_blocked() -> bool:
	return not _incoming.is_empty()


## True when the last poll found the socket drained rather than stopping at its receive cap or pressure.
func receive_drained() -> bool:
	return _receive_drained


## Only replies accepted by the legacy peer during the last direct poll qualify.
func accepted_quality_reply(uuid: String, channel: int, token: PackedByteArray) -> bool:
	return [channel, token] in _quality_replies.get(uuid, [])


func sent_channel_instance_id(uuid: String) -> int:
	return _sent_channels.get(uuid, 0)


## The channel object identifies a physical route. For a positive size, require send readiness too.
func channel_instance_id(uuid: String, ready_for_bytes: int = 0) -> int:
	if _gate() != Code.OK:
		return 0
	var entry: Dictionary = _peer_entry(_transport.get_ref(), Membership.uuid_to_peer_id(uuid))
	var channel: Object = _gameplay_channel(entry)
	if ready_for_bytes > 0 and _channel_gate(entry, channel, ready_for_bytes) != Code.OK:
		return 0
	return channel.get_instance_id() if _gate() == Code.OK and is_instance_valid(channel) else 0


## Owned destination of the actual send refusal in the last poll, or empty.
func refused_destination() -> PackedByteArray:
	return _refused_destination.duplicate()
