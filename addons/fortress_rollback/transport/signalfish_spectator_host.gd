class_name FortressSignalFishSpectatorHost
extends RefCounted

# gdlint: disable=constant-name,max-returns
const Publisher = preload("res://addons/fortress_rollback/core/spectator_publisher.gd")
const Stream = preload("res://addons/fortress_rollback/core/spectator_stream.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const Types = preload("res://addons/fortress_rollback/transport/signalfish_relay_types.gd")
const ViewerRelay = preload("res://addons/fortress_rollback/transport/signalfish_spectator_relay.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Code = Types.Code
const FINALIZED: int = 5


class Options:
	extends RefCounted
	var max_packet_bytes: int = 65479
	var max_sends_per_poll: int = 8
	var max_socket_buffered_bytes: int = 262144
	var offer_retry_us: int = 1000000
	var keepalive_interval_us: int = 1000000


var _client: WeakRef
var _sdk_config: WeakRef
var _publisher: Publisher
var _host: Session
var _source_config: RefCounted
var _player: String
var _room: String
var _viewer: String
var _options: Options
var _callbacks: Dictionary = { }
var _failure: int = Code.OK
var _web_socket_budget: int = Types.stock_web_socket_budget()
var _busy: bool = false
var _checking: bool = false
var _revision: int = 0
var _last_poll: int = -1
var _last_offer: int = -1
var _last_sent: int = -1
var _pulse_next: bool = false


## Publish one pre-admitted viewer's stream from frame zero, without changing player membership.
func configure(
	client: Object,
	sdk_config: Object,
	protocol_info: Object,
	host: Session,
	viewer_uuid: String,
	identity: PackedByteArray,
	key: PackedByteArray,
	digest: PackedByteArray,
	options: Options = null,
) -> int:
	if _client != null or _busy or _checking:
		return Code.WRONG_STATE
	_busy = true
	var revision: int = _revision
	var owner: WeakRef = weakref(self)
	var invalidate: Callable = func(_a: Variant = null, _b: Variant = null, _c: Variant = null, _d: Variant = null) -> void:
		var target: RefCounted = owner.get_ref()
		if target != null and target._revision == revision:
			target._revision += 1
	var pending_signals: Array[String] = []
	if is_instance_valid(client):
		for signal_name: String in ViewerRelay.LIFETIME_SIGNALS:
			if client.has_signal(signal_name):
				client.connect(signal_name, invalidate)
				pending_signals.append(signal_name)
	var viewer_left: Callable = func(departed_uuid: String, _reason: int, _spectators: Array) -> void:
		if departed_uuid == viewer_uuid:
			invalidate.call()
	if is_instance_valid(client) and client.has_signal("spectator_disconnected"):
		client.connect("spectator_disconnected", viewer_left)
	var code: int = _configure(client, sdk_config, protocol_info, host, viewer_uuid, identity, key, digest, options)
	if is_instance_valid(client):
		for signal_name: String in pending_signals:
			if client.is_connected(signal_name, invalidate):
				client.disconnect(signal_name, invalidate)
	if is_instance_valid(client) and client.has_signal("spectator_disconnected") and client.is_connected("spectator_disconnected", viewer_left):
		client.disconnect("spectator_disconnected", viewer_left)
	_busy = false
	return code


func _configure(
	client: Object,
	sdk_config: Object,
	protocol_info: Object,
	host: Session,
	viewer_uuid: String,
	identity: PackedByteArray,
	key: PackedByteArray,
	digest: PackedByteArray,
	options: Options,
) -> int:
	var revision: int = _revision
	var controls: Options = Options.new()
	if options != null:
		for field: String in ["max_packet_bytes", "max_sends_per_poll", "max_socket_buffered_bytes", "offer_retry_us", "keepalive_interval_us"]:
			controls.set(field, options.get(field))
	if client == null or sdk_config == null or protocol_info == null or host == null or not Membership.valid_uuid(viewer_uuid) or not _valid_options(controls):
		return Code.INVALID_ARGUMENT
	for method: String in ["get_room_id", "get_player_id", "get_session_state", "get_connection_state", "get_buffered_amount", "send_game_data_binary"]:
		if not client.has_method(method):
			return Code.INVALID_ARGUMENT
	if not protocol_info.has_method("to_dict"):
		return Code.INVALID_ARGUMENT
	# Variant crosses the optional SDK protocol-info boundary.
	var info: Variant = protocol_info.call("to_dict")
	var protocol_version: Variant = protocol_info.get("protocol_version")
	var server_limit: Variant = protocol_info.get("max_outbound_message_size")
	if revision != _revision:
		return Code.WRONG_STATE
	var snapshot: Dictionary = _read_observation(client, sdk_config, revision)
	if snapshot.is_empty():
		return Code.WRONG_STATE
	var sdk: Dictionary = snapshot.config
	var observed: Dictionary = snapshot.client
	if not info is Dictionary or not info.get("capabilities") is Array or info.capabilities.size() > 64 or "spectator_relay" not in info.capabilities:
		return Code.INCOMPATIBLE_MODE
	if not protocol_version is int or protocol_version < 3 or not ViewerRelay._raw_snapshot(sdk):
		return Code.INCOMPATIBLE_MODE
	if not info.get("game_data_formats") is Array or info.game_data_formats.size() > 16 or "message_pack" not in info.game_data_formats:
		return Code.INCOMPATIBLE_MODE
	if not _send_limits_fit(snapshot, controls):
		return Code.TOO_LARGE
	if not server_limit is int or server_limit < controls.max_packet_bytes + 128:
		return Code.TOO_LARGE
	if snapshot != _read_observation(client, sdk_config, revision) or revision != _revision:
		return Code.WRONG_STATE
	if observed.get_connection_state != ViewerRelay.CONNECTED or observed.get_session_state != FINALIZED:
		return Code.WRONG_STATE
	var player: Variant = observed.get_player_id
	var room: Variant = observed.get_room_id
	if not player is String or not Membership.valid_uuid(player) or not room is String or room.is_empty() or player == viewer_uuid:
		return Code.WRONG_STATE
	var publisher: Publisher = Publisher.new()
	if publisher.configure(host, identity, key, digest, controls.max_packet_bytes) != S.Code.OK:
		return Code.INVALID_ARGUMENT
	if revision != _revision:
		return Code.WRONG_STATE
	_client = weakref(client)
	_sdk_config = weakref(sdk_config)
	_publisher = publisher
	_host = host
	_source_config = host._config
	_player = player
	_room = room
	_viewer = viewer_uuid
	_options = Options.new()
	for field: String in ["max_packet_bytes", "max_sends_per_poll", "max_socket_buffered_bytes", "offer_retry_us", "keepalive_interval_us"]:
		_options.set(field, controls.get(field))
	_revision += 1
	var installed_revision: int = _revision
	var owner: WeakRef = weakref(self)
	for signal_name: String in ViewerRelay.LIFETIME_SIGNALS:
		if client.has_signal(signal_name):
			_callbacks[signal_name] = func(_a: Variant = null, _b: Variant = null, _c: Variant = null, _d: Variant = null) -> void:
				var target: RefCounted = owner.get_ref()
				if target != null and target._revision == installed_revision and target._failure == Code.OK:
					target._failure = Code.WRONG_STATE
			client.connect(signal_name, _callbacks[signal_name])
	if client.has_signal("spectator_disconnected"):
		_callbacks.spectator_disconnected = func(departed_uuid: String, _reason: int, _spectators: Array) -> void:
			var target: RefCounted = owner.get_ref()
			if target != null and target._revision == installed_revision and departed_uuid == target._viewer and target._failure == Code.OK:
				target._failure = Code.WRONG_STATE
		client.connect("spectator_disconnected", _callbacks.spectator_disconnected)
	return Code.OK


## Deliver ACCEPT only after a separate service authenticates the pre-admitted viewer UUID.
## SDK spectator game-data sends are forbidden; packet authentication alone does not admit a viewer.
func receive_accept(authenticated_viewer_uuid: String, packet: PackedByteArray) -> Types.Result:
	var gate: int = _gate().code
	if gate != Code.OK or _busy:
		return Types.Result.new(gate if gate != Code.OK else Code.WRONG_STATE)
	if authenticated_viewer_uuid != _viewer:
		return Types.Result.new(Code.WRONG_SOURCE)
	return _peer_result(_publisher.receive_accept(packet))


## Bounded SDK sends retain exact refused rows. Time is monotonic, injected microseconds.
## Socket headroom is capped by both the adapter and the current SDK configuration.
func poll(now_us: int) -> Types.Result:
	var result: Types.Result = Types.Result.new(_gate().code)
	if result.code != Code.OK:
		return result
	if _busy or now_us < 0 or now_us < _last_poll:
		result.code = Code.INVALID_ARGUMENT
		return result
	if _host._mutation_code() == S.Code.BUSY:
		result.code = Code.BACKPRESSURE
		return result
	_last_poll = now_us
	var revision: int = _revision
	_busy = true
	var blocked: bool = false
	for _index: int in _options.max_sends_per_poll:
		var packet: PackedByteArray
		var offered: bool = _publisher.agreement_version() == 0
		if offered:
			if _publisher.agreement_reason() != S.Code.OK:
				result.peer_code = _publisher.agreement_reason()
				result.code = Code.PEER_FAILURE
				break
			if _last_offer >= 0 and now_us - _last_offer < _options.offer_retry_us:
				break
			packet = _publisher.encode_offer()
		else:
			var prepared: S.InputResult = _publisher.prepare_packet()
			result.peer_code = prepared.code
			if prepared.code == S.Code.TERMINATED:
				break
			if prepared.code not in [S.Code.OK, S.Code.PREDICTION_STALL]:
				result.code = Code.BACKPRESSURE if prepared.code == S.Code.BUSY else Code.PEER_FAILURE
				break
			var heartbeat: PackedByteArray = _heartbeat(now_us)
			packet = heartbeat if _pulse_next and not heartbeat.is_empty() else prepared.bytes
			if prepared.code == S.Code.PREDICTION_STALL:
				packet = heartbeat
			if not packet.is_empty() and packet[5] == Stream.KEEPALIVE:
				_pulse_next = false
		if packet.is_empty():
			break
		result.code = _send(packet)
		if result.code != Code.OK:
			if result.code == Code.BACKPRESSURE and packet[5] in [Stream.ROW, Stream.END]:
				blocked = true
				_pulse_next = true
				if not _heartbeat(now_us).is_empty():
					continue
			break
		_last_sent = now_us
		result.sent += 1
		if offered:
			_last_offer = now_us
			break
		if packet[5] == Stream.KEEPALIVE:
			break
		_pulse_next = false
		result.peer_code = _publisher.acknowledge_packet(packet)
		if result.peer_code != S.Code.OK:
			result.code = Code.BACKPRESSURE if result.peer_code == S.Code.BUSY else Code.PEER_FAILURE
			break
	_busy = false
	if blocked and result.code == Code.OK:
		result.code = Code.BACKPRESSURE
	if revision != _revision:
		result.code = Code.WRONG_STATE
		return result
	if result.code not in [Code.OK, Code.BACKPRESSURE]:
		_failure = result.code
	return result


## Freeze the fully confirmed exclusive end; poll sends the remaining rows, then END.
func finish_host() -> Types.Result:
	var gate: int = _gate().code
	if gate != Code.OK or _busy:
		return Types.Result.new(gate if gate != Code.OK else Code.WRONG_STATE)
	return _peer_result(_publisher.finish_host())


func status() -> Dictionary:
	return {
		"code": _gate().code,
		"next_frame": _publisher.next_frame() if _publisher != null else 0,
		"agreed_version": _publisher.agreement_version() if _publisher != null else 0,
	}


## Detach publication only; player gameplay and confirmation remain owned by the caller.
func detach() -> void:
	_revision += 1
	var client: Object = _client.get_ref() if _client != null else null
	if is_instance_valid(client):
		for signal_name: String in _callbacks:
			if client.is_connected(signal_name, _callbacks[signal_name]):
				client.disconnect(signal_name, _callbacks[signal_name])
	_callbacks.clear()
	_client = null
	_sdk_config = null
	_publisher = null
	_host = null
	_source_config = null
	_failure = Code.OK
	_last_poll = -1
	_last_offer = -1
	_last_sent = -1
	_pulse_next = false


func _heartbeat(now_us: int) -> PackedByteArray:
	if _last_sent >= 0 and now_us - _last_sent < _options.keepalive_interval_us:
		return PackedByteArray()
	return _publisher.encode_keepalive()


func _send(packet: PackedByteArray) -> int:
	var gate: int = _gate().code
	if gate != Code.OK:
		return gate
	var client: Object = _client.get_ref()
	var revision: int = _revision
	# Variant validates SDK/custom transport returns before coercion.
	var buffered: Variant = client.call("get_buffered_amount")
	if revision != _revision:
		return Code.WRONG_STATE
	var snapshot: Dictionary = _gate()
	if snapshot.code != Code.OK:
		return snapshot.code
	if _host._mutation_code() == S.Code.BUSY:
		return Code.BACKPRESSURE
	if not buffered is int or buffered < 0:
		return Code.SDK_FAILURE
	var socket_budget: int = mini(_options.max_socket_buffered_bytes, snapshot.config.max_buffered_bytes)
	if _web_socket_budget > 0:
		socket_budget = mini(socket_budget, _web_socket_budget)
	var send_size: int = packet.size() + snapshot.wire_overhead
	if buffered > socket_budget - send_size:
		return Code.BACKPRESSURE
	var sent: Variant = client.call("send_game_data_binary", packet.duplicate())
	if revision != _revision:
		return Code.WRONG_STATE
	gate = _gate().code
	if gate != Code.OK:
		return gate
	if not sent is int:
		return Code.SDK_FAILURE
	return Code.OK if sent == OK else (Code.BACKPRESSURE if sent in [ERR_BUSY, ERR_OUT_OF_MEMORY] else Code.SDK_FAILURE)


func _gate() -> Dictionary:
	if _client == null or _checking:
		return { "code": Code.WRONG_STATE }
	if _failure != Code.OK:
		return { "code": _failure }
	_checking = true
	var revision: int = _revision
	var client: Object = _client.get_ref()
	var config: Object = _sdk_config.get_ref()
	var host: Session = _host
	var source_config: RefCounted = _source_config
	var snapshot: Dictionary = _read_observation(client, config, revision)
	var failure: int = Code.OK
	if snapshot.is_empty() or snapshot != _read_observation(client, config, revision):
		failure = Code.WRONG_STATE
	elif not ViewerRelay._raw_snapshot(snapshot.config):
		failure = Code.INCOMPATIBLE_MODE
	elif not _send_limits_fit(snapshot, _options):
		failure = Code.TOO_LARGE
	elif (
		snapshot.client.get_connection_state != ViewerRelay.CONNECTED or snapshot.client.get_session_state != FINALIZED
		or snapshot.client.get_room_id != _room or snapshot.client.get_player_id != _player or host._config != source_config
	):
		failure = Code.WRONG_STATE
	elif host._mutation_code() not in [S.Code.OK, S.Code.BUSY]:
		failure = Code.PEER_FAILURE
	_checking = false
	if revision != _revision:
		return { "code": Code.WRONG_STATE }
	if _failure == Code.OK:
		_failure = failure
	snapshot["code"] = _failure
	return snapshot


func _read_observation(client: Object, config: Object, revision: int) -> Dictionary:
	if revision != _revision or _failure != Code.OK or not is_instance_valid(client) or not is_instance_valid(config):
		return { }
	# Read the negotiated broadcast carrier before the identity and limits its getter can change.
	var carrier: Variant = client.call("has_addressed_binary_game_data") if client.has_method("has_addressed_binary_game_data") else false
	if not carrier is bool:
		return { }
	var sdk: Dictionary = { }
	for field: String in ["game_data_format", "decode_msgpack_payloads", "max_outbound_frame_bytes", "max_buffered_bytes"]:
		if revision != _revision or _failure != Code.OK or not is_instance_valid(config):
			return { }
		sdk[field] = config.get(field)
	var observed: Dictionary = { }
	for method: String in ["get_connection_state", "get_session_state", "get_player_id", "get_room_id"]:
		if revision != _revision or _failure != Code.OK or not is_instance_valid(client):
			return { }
		observed[method] = client.call(method)
	if revision != _revision or _failure != Code.OK or not is_instance_valid(client) or not is_instance_valid(config):
		return { }
	return { "config": sdk, "client": observed, "wire_overhead": int(carrier) }


func _send_limits_fit(snapshot: Dictionary, controls: Options) -> bool:
	var sdk: Dictionary = snapshot.config
	var size: int = controls.max_packet_bytes + snapshot.wire_overhead
	return (
		sdk.max_outbound_frame_bytes is int and sdk.max_outbound_frame_bytes >= size and sdk.max_buffered_bytes is int
		and sdk.max_buffered_bytes >= size and controls.max_socket_buffered_bytes >= size and (_web_socket_budget <= 0 or _web_socket_budget >= size)
	)


static func _valid_options(options: Options) -> bool:
	return (
		options.max_packet_bytes >= Stream.NEGOTIATION_BYTES and options.max_packet_bytes <= 65479 and options.max_sends_per_poll >= 1 and options.max_sends_per_poll <= 4096
		and options.max_socket_buffered_bytes >= options.max_packet_bytes and options.max_socket_buffered_bytes <= 16777216 and options.offer_retry_us >= 1
		and options.offer_retry_us <= 60000000 and options.keepalive_interval_us >= 1 and options.keepalive_interval_us <= 60000000
	)


static func _peer_result(code: int) -> Types.Result:
	var result: Types.Result = Types.Result.new(Code.OK if code == S.Code.OK else (Code.BACKPRESSURE if code in [S.Code.BUSY, S.Code.PREDICTION_STALL] else Code.PEER_FAILURE))
	result.peer_code = code
	return result
