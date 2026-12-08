class_name FortressSignalFishRelayTypes
extends RefCounted

enum Code {
	OK,
	INVALID_ARGUMENT,
	WRONG_STATE,
	INCOMPATIBLE_MODE,
	INVALID_ENVELOPE,
	WRONG_SOURCE,
	WRONG_SESSION,
	NOT_RECIPIENT,
	TOO_LARGE,
	BACKPRESSURE,
	RECEIVE_OVERFLOW,
	SDK_FAILURE,
	PEER_FAILURE,
}


## Plain-language name for a transport result code, including the fallback coordinator
## which reuses this enum. This is a separate numeric space from the session reasons and
## the protocol endpoint codes, so it keeps its own text; unknown codes keep their number.
static func reason_text(code: int) -> String:
	match code:
		Code.OK:
			return "no failure"
		Code.INVALID_ARGUMENT:
			return "invalid call"
		Code.WRONG_STATE:
			return "transport is not configured for this call"
		Code.INCOMPATIBLE_MODE:
			return "binary transport mode was not negotiated"
		Code.INVALID_ENVELOPE:
			return "malformed transport envelope"
		Code.WRONG_SOURCE:
			return "packet from the wrong source"
		Code.WRONG_SESSION:
			return "packet from another match"
		Code.NOT_RECIPIENT:
			return "packet addressed to another peer"
		Code.TOO_LARGE:
			return "packet or batch exceeds an agreed size bound"
		Code.BACKPRESSURE:
			return "transport queues are full"
		Code.RECEIVE_OVERFLOW:
			return "received packets exceeded the receive queue limits"
		Code.SDK_FAILURE:
			return "the transport sdk failed"
		Code.PEER_FAILURE:
			return "a peer endpoint failed"
		_:
			return "failure code %d" % code


class Options:
	extends RefCounted
	var max_packet_bytes: int = 65479
	var max_pending_packets: int = 128
	var max_pending_bytes: int = 1048576
	var max_received_packets: int = 128
	var max_received_bytes: int = 1048576
	var max_sends_per_poll: int = 8
	var max_receives_per_poll: int = 8
	var max_socket_buffered_bytes: int = 262144


class Result:
	extends RefCounted
	var code: int = Code.OK
	var sent: int = 0
	var received: int = 0
	## Transport items taken off the wire since the previous poll, refused ones included.
	## A refused item is still traffic: valid work can sit behind it.
	var activity: int = 0
	var peer_code: int = 0
	## The receiver kept its current head when it hit backpressure.
	var receive_blocked: bool = false
	## True when the current send head failed the capacity check.
	var send_capacity_blocked: bool = false
	## Buffered byte reading at that check, including invalid negative readings.
	var send_blocked_at: int = 0


	func _init(value: int = Code.OK) -> void:
		code = value


## Stock Godot web sockets reject sends that reach their outbound capacity.
static func stock_web_socket_budget() -> int:
	if not OS.has_feature("web"):
		return 0
	var capacity: int = int(ClassDB.class_get_property_default_value("WebSocketPeer", "outbound_buffer_size"))
	return maxi(0, capacity - 1)


static func valid_options(options: Options) -> bool:
	return (
		(
			(
				(
					(
						(
							(
								options != null and options.max_packet_bytes >= 44 and options.max_packet_bytes <= 65479 \
										and options.max_pending_packets >= 1
								and options.max_pending_packets <= 4096
							) \
									and options.max_received_packets >= 1
							and options.max_received_packets <= 4096
						) \
								and options.max_pending_bytes >= options.max_packet_bytes + 57
						and options.max_pending_bytes <= 16777216
					) \
							and options.max_received_bytes >= options.max_packet_bytes + 57
					and options.max_received_bytes <= 16777216
				) \
						and options.max_sends_per_poll >= 1
				and options.max_sends_per_poll <= options.max_pending_packets
			) \
					and options.max_receives_per_poll >= 1
			and options.max_receives_per_poll <= options.max_received_packets
		) \
				and options.max_socket_buffered_bytes >= options.max_packet_bytes + 57
		and options.max_socket_buffered_bytes <= 16777216
	)


static func copy_options(options: Options) -> Options:
	var owned: Options = Options.new()
	for field: String in [
		"max_packet_bytes",
		"max_pending_packets",
		"max_pending_bytes",
		"max_received_packets",
		"max_received_bytes",
		"max_sends_per_poll",
		"max_receives_per_poll",
		"max_socket_buffered_bytes",
	]:
		owned.set(field, options.get(field))
	return owned
