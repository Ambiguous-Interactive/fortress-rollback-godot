class_name FortressSignalFishRelay
extends RefCounted

const Types = preload("res://addons/fortress_rollback/transport/signalfish_relay_types.gd")
const Envelope = preload("res://addons/fortress_rollback/transport/signalfish_relay_envelope.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const Code = Types.Code # gdlint-ignore constant-name
const Options = Types.Options # gdlint-ignore constant-name
const Result = Types.Result # gdlint-ignore constant-name
const ADDRESSED_BINARY_GAME_DATA_CAPABILITY: String = "addressed_binary_game_data"
const ADDRESSED_WIRE_OVERHEAD: int = 17
const NEGOTIATED_WIRE_OVERHEAD: int = 1
# The server's per-encoding limit fits inside its 64 MiB maximum frame size.
const MAX_ADVERTISED_PAYLOAD_BYTES: int = 67108864


class Outgoing:
	extends RefCounted
	var recipient: String
	var envelope: PackedByteArray


	func _init(to_uuid: String, bytes: PackedByteArray) -> void:
		recipient = to_uuid
		envelope = bytes


class Incoming:
	extends RefCounted
	var sender: String
	var payload: PackedByteArray


	func _init(from_uuid: String, bytes: PackedByteArray) -> void:
		sender = from_uuid
		payload = bytes


var _client: WeakRef = null
var _sdk_config: WeakRef = null
var _membership: Membership
var _adapter: Adapter
var _peer: Peer
var _receive_packet: Callable
var _options: Types.Options
var _session: PackedByteArray = PackedByteArray()
var _local_wire_uuid: PackedByteArray
var _remote_wire_uuids: Dictionary = { }
var _pending: Array[Outgoing] = []
var _attachment_revision: int = -1
var _addressed_revision: int = -1
var _tracks_addressed_plan: bool = false
var _addressed_active: bool = false
var _wire_overhead: int = 0
var _web_socket_budget: int = Types.stock_web_socket_budget()
var _received: Array[Incoming] = []
var _pending_bytes: int = 0
var _received_bytes: int = 0
var _last_received_us: Dictionary = { }
var _receive_overflow: Dictionary = { }
# Variant carries the peer's nullable handshake token owned by the current FIFO head.
var _receive_token: Variant = null
var _receive_token_ready: bool = false
var _failure: int = Code.OK
var _last_receive: int = Code.OK
var _rejected: int = 0
var _ignored: int = 0
# Binary frames the SDK handed over since the previous poll, refused ones included.
# A refused frame is still traffic: valid work can sit behind it.
var _traffic: int = 0
# Last poll's traffic and sends, so a caller can tell an idle transport from a busy one.
var _activity: int = 0
var _sent: int = 0
var _busy: bool = false
var _detach_requested: bool = false


## Use actual SDK config and ProtocolInfo observed before joining; JSON fallback is refused.
func configure(client: Object, sdk_config: Object, protocol_info: Object, membership: Membership, adapter: Adapter, peer: Peer, options: Types.Options = null) -> int:
	return _configure(client, sdk_config, protocol_info, membership, adapter, peer, options, Callable())


## The receiver accepts (sender_uuid, owned_bytes) and returns an I.Code.
func configure_packet_receiver(
	client: Object,
	sdk_config: Object,
	protocol_info: Object,
	membership: Membership,
	adapter: Adapter,
	receive_packet: Callable,
	options: Types.Options = null,
) -> int:
	return _configure(client, sdk_config, protocol_info, membership, adapter, null, options, receive_packet)


func _configure(
	client: Object,
	sdk_config: Object,
	protocol_info: Object,
	membership: Membership,
	adapter: Adapter,
	peer: Peer,
	options: Types.Options,
	receive_packet: Callable,
) -> int:
	if _client != null or _busy:
		return Code.WRONG_STATE
	_busy = true
	var code: int = _bind(client, sdk_config, protocol_info, membership, adapter, peer, options, receive_packet)
	_busy = false
	if _detach_requested:
		detach()
		return Code.WRONG_STATE
	return code


func _bind(
	client: Object,
	sdk_config: Object,
	protocol_info: Object,
	membership: Membership,
	adapter: Adapter,
	peer: Peer,
	options: Types.Options,
	receive_packet: Callable,
) -> int:
	var controls: Types.Options = Types.Options.new() if options == null else Types.copy_options(options)
	if client == null or sdk_config == null or protocol_info == null or membership == null or adapter == null or not Types.valid_options(controls):
		return Code.INVALID_ARGUMENT
	if (peer != null) == receive_packet.is_valid():
		return Code.INVALID_ARGUMENT
	if not client.has_method("send_game_data_binary") or not client.has_signal("game_data_binary_received") or not protocol_info.has_method("to_dict"):
		return Code.INVALID_ARGUMENT
	var attachment: int = adapter.recorded_relay_status(client, membership).attachment_revision
	# Variant is the optional SDK's public protocol-info object boundary.
	var data: Variant = protocol_info.call("to_dict")
	if not data is Dictionary or not data.get("game_data_formats") is Array or data.game_data_formats.size() > 16:
		return Code.INCOMPATIBLE_MODE
	if not is_instance_valid(protocol_info):
		return Code.WRONG_STATE
	var initial_payload_limit: int = _message_pack_payload_limit(data)
	if initial_payload_limit < 0:
		return Code.INVALID_ARGUMENT
	var version: Variant = protocol_info.get("protocol_version")
	if not version is int or version < 3 or "message_pack" not in data.game_data_formats or not _raw_mode(sdk_config):
		return Code.INCOMPATIBLE_MODE
	if _detach_requested or not is_instance_valid(client) or not is_instance_valid(sdk_config):
		return Code.WRONG_STATE
	if membership.handshake_message() == null or client.call("get_player_id") != membership.local_uuid():
		return Code.INVALID_ARGUMENT
	# Variant is the optional SDK capability return. Require an explicit boolean confirmation.
	var capability: Variant = client.call("has_addressed_binary_game_data") if client.has_method("has_addressed_binary_game_data") else false
	if _detach_requested or not is_instance_valid(client):
		return Code.WRONG_STATE
	var negotiated: bool = capability is bool and capability
	var can_address: bool = negotiated and client.has_method("send_game_data_binary_to")
	var tracks_addressed_plan: bool = can_address and adapter.follows_transport_plans()
	var state: Dictionary = _adapter_status(adapter, client, membership, true)
	if _detach_requested or not is_instance_valid(client) or not is_instance_valid(sdk_config) or attachment < 0 or state.attachment_revision != attachment:
		return Code.WRONG_STATE
	var observed_revision: int = adapter.recorded_lifetime_revision()
	# Read the local and advertised limits together after the other SDK callbacks.
	var limits: Dictionary = _relay_limits(protocol_info, sdk_config)
	if limits.is_empty():
		return Code.INVALID_ARGUMENT
	if (
		limits.message_pack_payload_bytes != initial_payload_limit or _relay_limits(protocol_info, sdk_config) != limits \
				or _detach_requested
		or not is_instance_valid(client) or not is_instance_valid(sdk_config) or not is_instance_valid(protocol_info)
	) \
			or adapter.recorded_lifetime_revision() != observed_revision:
		return Code.WRONG_STATE
	var revision: int = state.lifetime_revision if can_address and not tracks_addressed_plan and state.addressed else -1
	# A retained envelope reserves enough room for any carrier it can use after a replan.
	var overhead: int = ADDRESSED_WIRE_OVERHEAD if revision >= 0 or tracks_addressed_plan else (NEGOTIATED_WIRE_OVERHEAD if negotiated else 0)
	var envelope_size: int = controls.max_packet_bytes + Envelope.HEADER_BYTES
	var send_size: int = envelope_size + overhead
	var receive_size: int = envelope_size + 128 + (NEGOTIATED_WIRE_OVERHEAD if negotiated else 0)
	if (
		limits.max_buffered_bytes < send_size or limits.max_outbound_frame_bytes < send_size \
				or controls.max_pending_bytes < send_size
		or controls.max_socket_buffered_bytes < send_size
	):
		return Code.TOO_LARGE
	# The server strips the outer binary carrier before checking the payload allowance.
	if initial_payload_limit > 0 and envelope_size > initial_payload_limit:
		return Code.TOO_LARGE
	if limits.max_inbound_frame_bytes < receive_size or limits.server_frame_bytes < receive_size:
		return Code.TOO_LARGE
	_client = weakref(client)
	_attachment_revision = state.attachment_revision
	_addressed_revision = revision
	_tracks_addressed_plan = tracks_addressed_plan
	_wire_overhead = overhead
	_sdk_config = weakref(sdk_config)
	_membership = membership
	_adapter = adapter
	_peer = peer
	_receive_packet = receive_packet
	_options = controls
	_session = membership.handshake_message().session_id
	var local_uuid: String = membership.local_uuid()
	_local_wire_uuid = local_uuid.replace("-", "").hex_decode()
	for uuid: String in membership.roster():
		if uuid != local_uuid:
			_remote_wire_uuids[uuid] = uuid.replace("-", "").hex_decode()
	client.connect("game_data_binary_received", _on_binary)
	return Code.OK


## Atomic batch ownership: retain the caller's drained batch until this returns OK.
## Every accepted packet is copied. A refusal leaves the caller's batch unchanged.
## TOO_LARGE means the batch cannot fit even when the queue is empty.
func enqueue_batch(packets: Array[Peer.Packet]) -> int:
	var gate: int = _gate()
	if gate != Code.OK:
		return gate
	if _busy:
		return Code.WRONG_STATE
	if packets.size() > _options.max_pending_packets:
		return Code.TOO_LARGE
	var needed: int = 0
	var destinations: Array[String] = []
	var limit: int = packet_limit()
	for packet: Peer.Packet in packets:
		if packet == null or packet.bytes.is_empty():
			return Code.INVALID_ARGUMENT
		if packet.bytes.size() > limit:
			return Code.TOO_LARGE
		needed += Envelope.HEADER_BYTES + packet.bytes.size() + _wire_overhead
		if needed > _options.max_pending_bytes:
			return Code.TOO_LARGE
		var uuid: String = _membership.uuid_for_remote_identity(packet.to)
		if uuid.is_empty():
			return Code.WRONG_SOURCE
		destinations.append(uuid)
	if packets.size() > _options.max_pending_packets - _pending.size() or needed > _options.max_pending_bytes - _pending_bytes:
		return Code.BACKPRESSURE
	for index: int in packets.size():
		var recipient: String = destinations[index]
		_pending.append(Outgoing.new(recipient, Envelope.encode(_session, _membership.local_uuid(), recipient, packets[index].bytes)))
	_pending_bytes += needed
	return Code.OK


## Drain bounded work with injected time. Recoverable peer/SDK pressure retains the exact FIFO head.
## next_token_factory(from_uuid) returns each next unique handshake token, if required.
func poll(now_us: int, next_token_factory: Callable = Callable()) -> Types.Result:
	var gate: int = _gate()
	if gate != Code.OK:
		return Types.Result.new(gate)
	if _busy or now_us < 0:
		return Types.Result.new(Code.INVALID_ARGUMENT)
	_busy = true
	var result: Types.Result = Types.Result.new()
	var use_default_peer_delivery: bool = _peer != null and _adapter.get_script() == Adapter
	for _index: int in mini(_options.max_receives_per_poll, _received.size()):
		var incoming: Incoming = _received[0]
		if _peer != null and not _receive_token_ready:
			var candidate: Variant = next_token_factory.call(incoming.sender) if next_token_factory.is_valid() else null
			result.code = _gate()
			if result.code != Code.OK:
				break
			if candidate != null and (not candidate is PackedByteArray or candidate.size() != 16):
				_receive_token = null
				_failure = Code.INVALID_ARGUMENT
				result.code = _failure
				break
			_receive_token = candidate.duplicate() if candidate is PackedByteArray else null
			_receive_token_ready = true
		result.code = _gate()
		if result.code != Code.OK:
			break
		if use_default_peer_delivery:
			result.peer_code = _membership.receive(_peer, incoming.payload, incoming.sender, now_us, _receive_token)
		elif _peer == null:
			result.peer_code = _receive_packet.call(incoming.sender, incoming.payload.duplicate())
		else:
			result.peer_code = _adapter.receive_relay(_peer, incoming.payload, incoming.sender, now_us, _receive_token)
		if result.peer_code == I.Code.OK and _peer != null:
			_consume_incoming(now_us)
			result.received += 1
		result.code = _gate(not use_default_peer_delivery)
		if result.code != Code.OK:
			break
		if result.peer_code == I.Code.OK:
			# Callable receivers confirm delivery only while their original binding remains live.
			if _peer == null:
				_consume_incoming(now_us)
				result.received += 1
			continue
		if result.peer_code in [I.Code.WRONG_SOURCE, I.Code.WRONG_CONNECTION]:
			_rejected += 1
			_consume_incoming()
			continue
		# Event-capacity pressure can commit termination. Only a live peer can retry.
		if result.peer_code == I.Code.BACKPRESSURE and (_peer == null or _peer.status().lifecycle == S.Lifecycle.RUNNING):
			result.code = Code.BACKPRESSURE
			break
		result.code = Code.PEER_FAILURE
		_failure = result.code
		break
	result.receive_blocked = result.code == Code.BACKPRESSURE
	if result.code in [Code.OK, Code.BACKPRESSURE]:
		for _index: int in mini(_options.max_sends_per_poll, _pending.size()):
			result.code = _gate()
			if result.code != Code.OK:
				break
			var client: Object = _client.get_ref()
			var transport: Object = client.get("transport")
			if not is_instance_valid(transport) or not transport.has_method("get_buffered_amount"):
				_failure = Code.SDK_FAILURE
				result.code = _failure
				break
			var buffered: int = transport.call("get_buffered_amount")
			result.code = _gate()
			if result.code != Code.OK:
				break
			var approved_revision: int = _adapter.recorded_lifetime_revision()
			var use_addressed: bool = _addressed_active
			var config: Object = _sdk_config.get_ref()
			if not is_instance_valid(config):
				result.code = Code.INCOMPATIBLE_MODE
				break
			var socket_budget: int = mini(_options.max_socket_buffered_bytes, config.get("max_buffered_bytes"))
			var current_transport: Object = client.get("transport") if is_instance_valid(client) else null
			result.code = _gate(false, approved_revision)
			if result.code != Code.OK:
				break
			if not is_instance_valid(transport) or current_transport != transport:
				_failure = Code.SDK_FAILURE
				result.code = _failure
				break
			var pending: Outgoing = _pending[0]
			var send_size: int = pending.envelope.size() + _wire_overhead
			if _web_socket_budget > 0:
				socket_budget = mini(socket_budget, _web_socket_budget)
			if buffered < 0 or socket_budget < send_size or buffered > socket_budget - send_size:
				result.send_capacity_blocked = true
				result.send_blocked_at = buffered
				result.code = Code.BACKPRESSURE
				break
			var bytes: PackedByteArray = pending.envelope.duplicate()
			var sent: Error = client.call("send_game_data_binary_to", pending.recipient, bytes) if use_addressed \
					else client.call("send_game_data_binary", bytes)
			# A callback can fence the session after the SDK has accepted these bytes.
			if sent == OK:
				_pending_bytes -= send_size
				_pending.pop_front()
				result.sent += 1
			result.code = _gate()
			if result.code != Code.OK:
				break
			if sent != OK:
				result.code = Code.BACKPRESSURE if sent == ERR_BUSY else Code.SDK_FAILURE
				if sent != ERR_BUSY:
					_failure = result.code
				break
	if result.receive_blocked and result.code == Code.OK:
		result.code = Code.BACKPRESSURE
	# The SDK hands frames over between polls, so this poll reports the window's arrivals.
	result.activity = _traffic
	_traffic = 0
	_activity = result.activity
	_sent = result.sent
	_busy = false
	if _detach_requested:
		result.code = Code.WRONG_STATE
		detach()
	return result


func _consume_incoming(accepted_at_us: int = -1) -> void:
	var incoming: Incoming = _received.pop_front()
	if accepted_at_us >= 0:
		_last_received_us[incoming.sender] = accepted_at_us
	_received_bytes -= incoming.payload.size() + Envelope.HEADER_BYTES
	_receive_token = null
	_receive_token_ready = false


func last_received_us(uuid: String) -> int:
	return _last_received_us.get(uuid, -1)


## A queued packet from this sender is within the next receive budget.
func may_receive_from(uuid: String) -> bool:
	if _received.is_empty():
		return false
	for index: int in mini(_options.max_receives_per_poll, _received.size()):
		if _received[index].sender == uuid:
			return true
	return false


## True when the last poll took nothing off the wire, sent nothing and holds no queued work.
## A refused frame still counts as traffic, so valid work queued behind it is never left queued.
func idle() -> bool:
	return _activity == 0 and _sent == 0 and _pending.is_empty() and _received.is_empty()


## True while the relay owns unsent output for this destination UUID.
func has_pending_for(recipient: String) -> bool:
	for outgoing: Outgoing in _pending:
		if outgoing.recipient == recipient:
			return true
	return false


func status() -> Dictionary:
	return {
		"code": _gate(),
		"pending_packets": _pending.size(),
		"pending_bytes": _pending_bytes,
		"received_packets": _received.size(),
		"received_bytes": _received_bytes,
		"last_receive_code": _last_receive,
		"rejected": _rejected,
		"ignored": _ignored,
		"receive_overflow": _receive_overflow.duplicate(),
	}


## Check whether the queue can accept another maximum-sized envelope.
func can_receive_packet() -> bool:
	return (
		_client != null and _failure == Code.OK and _received.size() < _options.max_received_packets
		and _options.max_packet_bytes + Envelope.HEADER_BYTES <= _options.max_received_bytes - _received_bytes
	)


func detach() -> void:
	if _busy:
		_detach_requested = true
		_failure = Code.WRONG_STATE
		return
	var client: Object = _client.get_ref() if _client != null else null
	if is_instance_valid(client) and client.is_connected("game_data_binary_received", _on_binary):
		client.disconnect("game_data_binary_received", _on_binary)
	_client = null
	_sdk_config = null
	_membership = null
	_adapter = null
	_peer = null
	_receive_packet = Callable()
	_local_wire_uuid.clear()
	_remote_wire_uuids.clear()
	_pending.clear()
	_attachment_revision = -1
	_addressed_revision = -1
	_tracks_addressed_plan = false
	_addressed_active = false
	_wire_overhead = 0
	_received.clear()
	_pending_bytes = 0
	_received_bytes = 0
	_last_received_us.clear()
	_receive_overflow.clear()
	_receive_token = null
	_receive_token_ready = false
	_traffic = 0
	_activity = 0
	_sent = 0
	_failure = Code.OK
	_detach_requested = false


func _on_binary(from_uuid: String, encoding: int, bytes: PackedByteArray) -> void:
	# Every frame the SDK hands over was taken off the wire, refused ones included.
	_traffic += 1
	var gate: int = _gate()
	if gate != Code.OK:
		_last_receive = gate
		return
	if encoding != 1:
		_reject(Code.INCOMPATIBLE_MODE)
		return
	if not _remote_wire_uuids.has(from_uuid):
		_reject(Code.WRONG_SOURCE)
		return
	var sender: PackedByteArray = _remote_wire_uuids[from_uuid]
	var code: int = Envelope.address_code(bytes, _options.max_packet_bytes, sender, _session, _local_wire_uuid)
	if code == Code.NOT_RECIPIENT:
		_ignored += 1
		_last_receive = Code.NOT_RECIPIENT
		return
	if code != Code.OK:
		_reject(code)
		return
	if _received.size() >= _options.max_received_packets or bytes.size() > _options.max_received_bytes - _received_bytes:
		_receive_overflow = {
			"packets": _received.size(),
			"bytes": _received_bytes,
			"packet_limit": _options.max_received_packets,
			"byte_limit": _options.max_received_bytes,
			"refused_bytes": bytes.size(),
		}
		_failure = Code.RECEIVE_OVERFLOW
		_reject(_failure)
		return
	_received.append(Incoming.new(from_uuid, bytes.slice(Envelope.HEADER_BYTES)))
	_received_bytes += bytes.size()
	_last_receive = Code.OK


func _gate(observe_sdk: bool = true, approved_revision: int = -1) -> int:
	if _client == null:
		return Code.WRONG_STATE
	if _failure != Code.OK:
		return _failure
	var binding: WeakRef = _client
	var adapter: Adapter = _adapter
	var client: Object = binding.get_ref()
	var config: Object = _sdk_config.get_ref()
	if not is_instance_valid(client) or not is_instance_valid(config):
		return Code.INCOMPATIBLE_MODE
	if observe_sdk and (not _raw_mode(config) or config.get("max_inbound_packets_per_poll") > 4096):
		return Code.INCOMPATIBLE_MODE
	var state: Dictionary = _adapter_status(adapter, client, _membership, observe_sdk)
	if _client != binding:
		return Code.WRONG_STATE
	if _failure != Code.OK:
		return _failure
	if state.attachment_revision != _attachment_revision or state.route not in ["mesh", "relay", "relay_required"] \
			or (_peer == null and not _receive_packet.is_valid()):
		return Code.WRONG_STATE
	if _addressed_revision >= 0 and (observe_sdk or adapter.get_script() == Adapter) and state.lifetime_revision != _addressed_revision:
		return Code.WRONG_STATE
	if not observe_sdk:
		# A new valid plan requires a fresh authority observation before publication.
		return Code.BACKPRESSURE if approved_revision >= 0 and state.lifetime_revision != approved_revision else Code.OK
	_addressed_active = _addressed_revision >= 0 or (_tracks_addressed_plan and state.addressed)
	return Code.OK


static func _adapter_status(adapter: Adapter, client: Object, membership: Membership, observe_sdk: bool) -> Dictionary:
	if not observe_sdk:
		return adapter.recorded_relay_status(client, membership)
	var state: Dictionary = adapter.relay_status(client, membership)
	if adapter.get_script() != Adapter:
		# A derived adapter can return the original status shape without the attachment stamp.
		state = state.duplicate()
		state["attachment_revision"] = adapter.recorded_relay_status(client, membership).attachment_revision
	return state


func _reject(code: int) -> void:
	_last_receive = code
	_rejected += 1


static func _relay_limits(protocol_info: Object, config: Object) -> Dictionary:
	if not is_instance_valid(protocol_info):
		return { }
	var data: Variant = protocol_info.call("to_dict")
	if not data is Dictionary or not is_instance_valid(protocol_info):
		return { }
	var payload_limit: int = _message_pack_payload_limit(data)
	if payload_limit < 0:
		return { }
	# The optional SDK exposes configuration values through Object.get().
	var advertised: Variant = protocol_info.get("max_outbound_message_size")
	if not is_instance_valid(config) or not _raw_mode(config):
		return { }
	var limits: Dictionary = { "server_frame_bytes": advertised if advertised is int else 0, "message_pack_payload_bytes": payload_limit }
	for field: String in ["max_outbound_frame_bytes", "max_inbound_frame_bytes", "max_buffered_bytes", "max_inbound_packets_per_poll"]:
		if not is_instance_valid(config):
			return { }
		var value: Variant = config.get(field)
		if not value is int or value < 1:
			return { }
		limits[field] = value
	return limits if is_instance_valid(protocol_info) and is_instance_valid(config) and limits.max_inbound_packets_per_poll <= 4096 else { }


static func _message_pack_payload_limit(data: Dictionary) -> int:
	# The pinned SDK preserves optional v3 disclosures in the public dictionary.
	if not data.has("game_data_limits"):
		return 0
	# SDK dictionaries carry JSON numbers as floats and may include other encodings.
	var disclosures: Variant = data.game_data_limits
	if not disclosures is Array or disclosures.is_empty() or disclosures.size() > 16:
		return -1
	var encodings: Dictionary = { }
	var message_pack_limit: int = 0
	for entry: Variant in disclosures:
		if not entry is Dictionary or not entry.get("encoding") is String:
			return -1
		var encoding: String = entry.encoding
		if encoding.is_empty() or encoding.length() > 64 or encodings.has(encoding):
			return -1
		var amount: Variant = entry.get("max_bytes")
		if not (amount is int or amount is float) or not (amount >= 1 and amount <= MAX_ADVERTISED_PAYLOAD_BYTES) or amount != floorf(float(amount)):
			return -1
		encodings[encoding] = true
		if encoding == "message_pack":
			message_pack_limit = int(amount)
	return message_pack_limit


static func _raw_mode(config: Object) -> bool:
	return config.get("game_data_format") == "message_pack" and config.get("decode_msgpack_payloads") == false


func matches_session(membership: Membership, adapter: Adapter, peer: Peer) -> bool:
	return peer != null and _peer == peer and _membership == membership and _adapter == adapter and _client != null


func matches_packet_receiver(membership: Membership, adapter: Adapter, receive_packet: Callable) -> bool:
	return _peer == null and _receive_packet == receive_packet and _membership == membership and _adapter == adapter and _client != null


## Fixed-plan addressed output cannot be reused by a replanning coordinator.
func uses_addressed_delivery() -> bool:
	return _addressed_revision >= 0


func packet_limit() -> int:
	if _options == null:
		return 0
	if _web_socket_budget > 0:
		return clampi(_web_socket_budget - Envelope.HEADER_BYTES - _wire_overhead, 0, _options.max_packet_bytes)
	return _options.max_packet_bytes
