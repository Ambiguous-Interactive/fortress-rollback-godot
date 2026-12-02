class_name FortressSignalFishWebSocketTransport
extends RefCounted

const SDK_SOCKET_PATH: String = "res://addons/signal_fish/transport/sf_websocket_transport.gd"
## Reserve enough receive space for the qualified eight-player relay burst.
const RECEIVE_BYTES: int = 1048576
# The SDK creates and connects the socket in one call.
const TRANSPORT_SOURCE: String = """
extends "%s"

var can_receive_packet: Callable
var expand_outbound: bool

func _drain_cap() -> int:
	# The pinned SDK checks this before reading each socket frame.
	if can_receive_packet.is_valid() and not can_receive_packet.call():
		return 0
	return super._drain_cap()

func _make_peer() -> SFWebSocketPeerAdapterScript:
	var socket: WebSocketPeer = WebSocketPeer.new()
	socket.inbound_buffer_size = %d
	if expand_outbound:
		socket.outbound_buffer_size = 1048576
	return SFWebSocketPeerAdapterScript.new(socket)
"""


static func is_available() -> bool:
	return ResourceLoader.exists(SDK_SOCKET_PATH)


## Install this SDK transport before connecting. The send limit stays at the
## engine default unless the caller requests the native backend profile.
static func create(expand_outbound: bool = false) -> RefCounted:
	if not is_available():
		return null
	var script: GDScript = GDScript.new()
	script.source_code = TRANSPORT_SOURCE % [SDK_SOCKET_PATH, RECEIVE_BYTES]
	if script.reload() != OK:
		return null
	var transport: RefCounted = script.new()
	transport.set("expand_outbound", expand_outbound)
	return transport
