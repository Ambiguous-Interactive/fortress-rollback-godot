class_name FortressSignalFishFallback
extends RefCounted

const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Protocol = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const Code = Relay.Code # gdlint-ignore constant-name
const Result = Relay.Result # gdlint-ignore constant-name


class Options:
	extends RefCounted
	var fallback_after_us: int = 1000000
	var restore_after_us: int = 1000000
	## Zero disables receive-based fallback. Both seats should leave time for relay before protocol expiry.
	var direct_silence_us: int = 0
	## Both legacy peers must enable this and send periodic quality reports.
	var probe_silent_channels: bool = false
	var max_pending_packets: int = 128
	var max_pending_bytes: int = 1048576
	var max_routes_per_poll: int = 8


class SilentRoute:
	extends RefCounted
	var channel: int
	var report_on_relay: bool = false
	var token: PackedByteArray = PackedByteArray()
	var sent_at: int = -1
	var confirmed_at: int = -1
	# The outstanding direct probe packet and its dispatch time anchor.
	var retry_to: PackedByteArray = PackedByteArray()
	var retry_bytes: PackedByteArray = PackedByteArray()


	func _init(instance_id: int) -> void:
		channel = instance_id


var _direct: Direct
var _relay: Relay
var _membership: Membership
var _adapter: Adapter
var _options: Options
var _revision: int = -1
var _replan_mesh: WeakRef
var _replan_peer: Peer
var _direct_options: Direct.Options
var _direct_active: bool = true
var _packet_limit: int = 0
var _last_now: int = -1
var _last_unobserved: bool = false
var _observed_clear_us: int = -1
var _resume_carried: Dictionary = { }
var _route_cursor: int = 0
var _pending: Array[Peer.Packet] = []
var _pending_bytes: int = 0
# Last poll's traffic and sends, so a caller can tell an idle route from a busy one.
var _activity: int = 0
var _sent: int = 0
var _unavailable_since: Dictionary = { }
var _relay_peers: Dictionary = { }
var _relay_since: Dictionary = { }
var _ready_since: Dictionary = { }
var _direct_since: Dictionary = { }
var _direct_proof_us: Dictionary = { }
var _silent_channels: Dictionary = { }
var _failure: int = Code.OK
var _busy: bool = false
var _detach_requested: bool = false


## Both transports must use the same frozen membership, adapter and packet receiver.
## Reserve their outgoing queues and poll calls exclusively for this coordinator.
func configure(direct: Direct, relay: Relay, membership: Membership, adapter: Adapter, peer: Peer, options: Options = null) -> int:
	return _configure(direct, relay, membership, adapter, peer, options, Callable())


## Compose transports configured with the same opaque packet receiver.
func configure_packet_receiver(direct: Direct, relay: Relay, membership: Membership, adapter: Adapter, receive_packet: Callable, options: Options = null) -> int:
	return _configure(direct, relay, membership, adapter, null, options, receive_packet)


## Keep the relay binding and rebind direct only after the SDK consumes a validated plan.
## A relay pinned to fixed recipient authority cannot follow new plans.
func configure_replanning(direct: Direct, relay: Relay, membership: Membership, adapter: Adapter, peer: Peer, mesh: Object, direct_options: Direct.Options) -> int:
	return configure_replanning_with_options(direct, relay, membership, adapter, peer, mesh, direct_options, null)


func configure_replanning_with_options(
	direct: Direct,
	relay: Relay,
	membership: Membership,
	adapter: Adapter,
	peer: Peer,
	mesh: Object,
	direct_options: Direct.Options,
	options: Options,
) -> int:
	if not is_instance_valid(mesh) or not mesh.has_method("get_multiplayer_peer") or not Direct.Types.valid_options(direct_options):
		return Code.INVALID_ARGUMENT
	if direct == null or direct.packet_limit() != 0 or (relay != null and relay.uses_addressed_delivery()):
		return Code.WRONG_STATE
	var code: int = _configure(direct, relay, membership, adapter, peer, options, Callable(), direct_options.max_packet_bytes)
	if code == Code.OK:
		_replan_mesh = weakref(mesh)
		_replan_peer = peer
		_direct_options = Direct.Types.copy_options(direct_options)
		_direct_active = false
		_revision = -1
	return code


func _configure(
	direct: Direct,
	relay: Relay,
	membership: Membership,
	adapter: Adapter,
	peer: Peer,
	options: Options,
	receive_packet: Callable,
	replan_packet_limit: int = 0,
) -> int:
	if _relay != null or _busy:
		return Code.WRONG_STATE
	if direct == null or relay == null or membership == null or adapter == null:
		return Code.INVALID_ARGUMENT
	var replanning: bool = replan_packet_limit > 0
	var packet_limit: int = mini(replan_packet_limit if replanning else direct.packet_limit(), relay.packet_limit())
	var controls: Options = Options.new() if options == null else options
	if (
		(
			(
				(
					(
						controls.fallback_after_us < 0 \
								or controls.fallback_after_us > 60000000
						or controls.restore_after_us < 0 or controls.restore_after_us > 60000000
					) \
							or controls.direct_silence_us < 0
					or controls.direct_silence_us > 60000000
				) \
						or controls.max_pending_packets < 1
				or controls.max_pending_packets > 4096
			) \
					or controls.max_pending_bytes < packet_limit
			or controls.max_pending_bytes > 16777216
		) \
				or controls.max_routes_per_poll < 1
		or controls.max_routes_per_poll > controls.max_pending_packets
	):
		return Code.INVALID_ARGUMENT
	if (peer != null) == receive_packet.is_valid() or (controls.probe_silent_channels and peer == null):
		return Code.INVALID_ARGUMENT
	if peer != null:
		if (not replanning and not direct.matches_session(membership, adapter, peer)) or not relay.matches_session(membership, adapter, peer):
			return Code.WRONG_STATE
	elif not direct.matches_packet_receiver(membership, adapter, receive_packet) or not relay.matches_packet_receiver(membership, adapter, receive_packet):
		return Code.WRONG_STATE
	if not replanning and (direct.status().code != Code.OK or direct.status().pending_packets != 0 or adapter.status().route != "mesh"):
		return Code.WRONG_STATE
	if relay.status().pending_packets != 0 or relay.status().code != Code.OK:
		return Code.WRONG_STATE
	_direct = direct
	_relay = relay
	_membership = membership
	_adapter = adapter
	_packet_limit = packet_limit
	_revision = adapter.status().lifetime_revision
	_options = Options.new()
	for field: String in ["fallback_after_us", "restore_after_us", "direct_silence_us", "probe_silent_channels", "max_pending_packets", "max_pending_bytes", "max_routes_per_poll"]:
		_options.set(field, controls.get(field))
	return Code.OK


## Atomic ownership: retain the entire drained batch until OK.
## TOO_LARGE means the batch cannot fit even when the queue is empty.
func enqueue_batch(packets: Array[Peer.Packet]) -> int:
	var gate: int = _gate()
	if gate != Code.OK or _busy:
		return gate if gate != Code.OK else Code.WRONG_STATE
	if packets.size() > _options.max_pending_packets:
		return Code.TOO_LARGE
	var needed: int = 0
	for packet: Peer.Packet in packets:
		if packet == null or packet.bytes.is_empty():
			return Code.INVALID_ARGUMENT
		if packet.bytes.size() > _packet_limit:
			return Code.TOO_LARGE
		if _membership.uuid_for_remote_identity(packet.to).is_empty():
			return Code.WRONG_SOURCE
		needed += packet.bytes.size()
		if needed > _options.max_pending_bytes:
			return Code.TOO_LARGE
	if packets.size() > _options.max_pending_packets - _pending.size() or needed > _options.max_pending_bytes - _pending_bytes:
		return Code.BACKPRESSURE
	for packet: Peer.Packet in packets:
		_pending.append(Peer.Packet.new(packet.to.duplicate(), packet.bytes.duplicate()))
	_pending_bytes += needed
	return Code.OK


## Monotonic injected time decides per-peer fallback; simulation history is untouched.
## Direct restoration waits for readiness and the destination's relay output to drain.
func poll(now_us: int, next_token_factory: Callable = Callable()) -> Relay.Result:
	var gate: int = _gate()
	if gate != Code.OK:
		return Result.new(gate)
	if _busy or now_us < 0 or now_us < _last_now:
		return Result.new(Code.INVALID_ARGUMENT)
	_busy = true
	var previous_now: int = _last_now
	_last_now = now_us
	if _replan_mesh != null:
		_sync_plan()
	if _failure != Code.OK:
		_busy = false
		var failed: Relay.Result = Result.new(_failure)
		if _detach_requested:
			detach()
		return failed
	_observe_readiness(now_us)
	_arm_direct_watches(now_us)
	# A local service gap is a page suspension only when the previous poll actually observed the
	# receive path. Hold the first post-resume output until the direct poll proves the gap was not
	# an unread/blocked interval, then relay before any original packet leaves.
	var hold_for_resume: bool = (
		previous_now >= 0 and _options.direct_silence_us > 0 \
				and now_us - previous_now >= _options.direct_silence_us
		and _direct_active and _adapter.status().route == "mesh" and not _last_unobserved and _has_direct_destination()
	)
	var result: Relay.Result = Result.new()
	var blocked: Dictionary = { }
	var remaining: Array[Peer.Packet] = []
	var direct_batch: Array[Peer.Packet] = []
	var probes: Array[Peer.Packet] = []
	var direct_destinations: Dictionary = { }
	var direct_blocked: bool = _direct_active and _direct.receive_blocked()
	var work: int = 0
	var pending: Array[Peer.Packet] = _fair_pending()
	if hold_for_resume:
		remaining.append_array(pending)
		pending.clear()
	for packet: Peer.Packet in pending:
		var uuid: String = _membership.uuid_for_remote_identity(packet.to)
		if _failure != Code.OK or work >= _options.max_routes_per_poll or blocked.has(uuid):
			remaining.append(packet)
			continue
		work += 1
		var use_direct: bool = _direct_active and _adapter.status().route == "mesh"
		var readiness: int = _direct.send_readiness(packet.to, packet.bytes.size()) if use_direct else Code.WRONG_STATE
		if readiness == Code.WRONG_STATE and use_direct:
			_failure = readiness
			remaining.append(packet)
			continue
		if readiness != Code.OK and not _unavailable_since.has(uuid):
			_unavailable_since[uuid] = now_us
		if not use_direct or (_unavailable_since.has(uuid) and now_us - int(_unavailable_since[uuid]) >= _options.fallback_after_us):
			if not _relay_peers.has(uuid):
				_activate_relay(uuid, "send_unavailable" if use_direct else "no_direct_route", readiness)
			_direct_since.erase(uuid)
		if _relay_peers.has(uuid) and direct_destinations.has(uuid):
			# A direct head can still be refused and reclaimed before this relay tail.
			remaining.append(packet)
			blocked[uuid] = true
			continue
		if not _relay_peers.has(uuid) and _wait_for_receive(uuid, now_us):
			# Check newly arrived direct data before spending the next input retry.
			remaining.append(packet)
			blocked[uuid] = true
			continue
		var code: int = Code.BACKPRESSURE
		if _relay_peers.has(uuid):
			code = _queue_relay_or_probe(uuid, packet, readiness, now_us, probes)
		elif readiness == Code.OK:
			code = _direct.enqueue_batch([packet])
		if code == Code.OK:
			_pending_bytes -= packet.bytes.size()
			if not _relay_peers.has(uuid):
				direct_batch.append(packet)
				direct_destinations[uuid] = true
		else:
			remaining.append(packet)
			blocked[uuid] = true
			result.code = code
	_pending = remaining
	# Normal direct packets get first use of the send budget. Probes are expendable.
	if not probes.is_empty() and _direct.enqueue_probe_batch(probes) != Code.OK:
		probes.clear()
	var direct_result: Relay.Result = _direct.poll(now_us, next_token_factory) if _direct_active else Result.new()
	var proof_anchor_us: int = _observed_clear_us
	var primary_sent: int = mini(direct_result.sent, direct_batch.size())
	for index: int in primary_sent:
		var uuid: String = _membership.uuid_for_remote_identity(direct_batch[index].to)
		_unavailable_since.erase(uuid)
		if _options.direct_silence_us > 0 and not _relay_peers.has(uuid):
			var channel: int = _direct.sent_channel_instance_id(uuid)
			var watch: Dictionary = _direct_since.get(uuid, { })
			if channel != 0 and channel != watch.get("channel"):
				_direct_since[uuid] = { "since": now_us, "channel": channel }
	if _options.probe_silent_channels:
		_observe_probes(now_us, probes, direct_result.sent - primary_sent, proof_anchor_us)
	if _direct_active and direct_result.code in [Code.OK, Code.BACKPRESSURE] and _direct.receive_drained():
		_observed_clear_us = now_us
	var refused: String = _membership.uuid_for_remote_identity(_direct.refused_destination())
	if not refused.is_empty() and not _unavailable_since.has(refused):
		_unavailable_since[refused] = now_us
	var reclaimed: Array[Peer.Packet] = _direct.reclaim_pending()
	for packet: Peer.Packet in reclaimed:
		_pending_bytes += packet.bytes.size()
	_pending = reclaimed + _pending
	result.sent += direct_result.sent
	result.received += direct_result.received
	result.activity = direct_result.activity
	result.peer_code = direct_result.peer_code
	if direct_result.code in [Code.PEER_FAILURE, Code.INVALID_ARGUMENT, Code.SDK_FAILURE] \
			or (direct_result.code == Code.WRONG_STATE and _adapter.status().route == "mesh"):
		_failure = direct_result.code
	elif _gate() == Code.OK:
		var relay_result: Relay.Result = _relay.poll(now_us, next_token_factory)
		result.sent += relay_result.sent
		result.received += relay_result.received
		result.activity += relay_result.activity
		result.peer_code = relay_result.peer_code
		if relay_result.code not in [Code.OK, Code.BACKPRESSURE]:
			_failure = relay_result.code
		else:
			result.code = (
				Code.BACKPRESSURE
				if relay_result.code == Code.BACKPRESSURE or direct_result.code == Code.BACKPRESSURE \
						or not _pending.is_empty()
				else Code.OK
			)
			var unobserved: bool = (
				not _direct_active or _adapter.status().route != "mesh" \
						or direct_blocked
				or _direct.receive_blocked()
			)
			if hold_for_resume and not unobserved:
				_activate_after_resume()
			else:
				_observe_direct_silence(now_us, unobserved)
			_last_unobserved = unobserved
	for uuid: String in _unavailable_since.keys():
		if not _relay_peers.has(uuid) and not _has_pending(uuid):
			_unavailable_since.erase(uuid)
	_activity = result.activity
	_sent = result.sent
	_busy = false
	gate = _gate()
	if gate != Code.OK:
		result.code = gate
	if _detach_requested:
		detach()
	return result


## True when the composed routes took nothing off the wire, sent nothing and hold no queued work.
## A refused packet still counts as traffic, so valid work queued behind it is never left queued.
func idle() -> bool:
	if _activity > 0 or _sent > 0 or not _pending.is_empty():
		return false
	if _direct == null or _relay == null:
		return true
	return _direct.idle() and _relay.idle()


func status() -> Dictionary:
	return {
		"code": _gate(),
		"pending_packets": _pending.size(),
		"pending_bytes": _pending_bytes,
		"relay_peers": _relay_peers.keys(),
		"direct": { } if _direct == null else _direct.status(),
		"relay": { } if _relay == null else _relay.status(),
	}


func _gate() -> int:
	if _relay == null:
		return Code.WRONG_STATE
	if _failure != Code.OK:
		return _failure
	var state: Dictionary = _adapter.status()
	var revision_changed: bool = state.lifetime_revision != _revision
	if state.route not in ["mesh", "relay", "relay_required"] or (revision_changed and (_busy if _replan_mesh != null else state.route == "mesh")):
		_failure = Code.WRONG_STATE
	if _failure == Code.OK and state.route == "mesh" and _direct_active and not revision_changed:
		_failure = _direct.status().code
	if _failure == Code.OK and _relay.status().code != Code.OK:
		_failure = _relay.status().code
	return _failure


func _sync_plan() -> void:
	var state: Dictionary = _adapter.status()
	if _failure != Code.OK:
		return
	if state.lifetime_revision != _revision:
		# Every poll reclaims unsent direct output into _pending. Only bytes
		# retained for receive on the retired direct transport are discarded.
		_direct.detach()
		_direct_active = false
		_ready_since.clear()
		_unavailable_since.clear()
		_direct_since.clear()
		_direct_proof_us.clear()
		_silent_channels.clear()
		_observed_clear_us = -1
		if _revision >= 0:
			for uuid: String in _membership.roster():
				if uuid != _membership.local_uuid() and not _relay_peers.has(uuid):
					_activate_relay(uuid, "plan_revision")
		_revision = state.lifetime_revision
	if not _direct_active and state.route == "mesh":
		var mesh: Object = _replan_mesh.get_ref()
		if not is_instance_valid(mesh):
			_failure = Code.WRONG_STATE
			return
		var code: int = _direct.configure(mesh, _membership, _adapter, _replan_peer, _direct_options)
		_direct_active = code == Code.OK
		if code not in [Code.OK, Code.WRONG_STATE]:
			_failure = code
	if _failure == Code.OK:
		_gate()


func _has_pending(uuid: String) -> bool:
	for packet: Peer.Packet in _pending:
		if _membership.uuid_for_remote_identity(packet.to) == uuid:
			return true
	return false


func _activate_relay(uuid: String, _trigger: String, _readiness: int = -1) -> void:
	if not _relay_peers.has(uuid):
		_relay_since[uuid] = _last_now
	_relay_peers[uuid] = true


## Detach the coordinator before releasing its transport objects.
func detach() -> void:
	if _busy:
		_detach_requested = true
		_failure = Code.WRONG_STATE
		_direct.detach()
		_relay.detach()
		return
	_direct = null
	_relay = null
	_membership = null
	_adapter = null
	_pending.clear()
	_pending_bytes = 0
	_activity = 0
	_sent = 0
	_unavailable_since.clear()
	_relay_peers.clear()
	_ready_since.clear()
	_direct_since.clear()
	_silent_channels.clear()
	_revision = -1
	_replan_mesh = null
	_replan_peer = null
	_direct_options = null
	_direct_active = true
	_packet_limit = 0
	_last_now = -1
	_last_unobserved = false
	_observed_clear_us = -1
	_resume_carried.clear()
	_route_cursor = 0
	_failure = Code.OK
	_detach_requested = false


func _fair_pending() -> Array[Peer.Packet]:
	var ordered: Array[Peer.Packet] = []
	var roster: PackedStringArray = _membership.roster()
	for offset: int in roster.size():
		var uuid: String = roster[(_route_cursor + offset) % roster.size()]
		for packet: Peer.Packet in _pending:
			if _membership.uuid_for_remote_identity(packet.to) == uuid:
				ordered.append(packet)
	_route_cursor = (_route_cursor + 1) % roster.size()
	return ordered


func _observe_readiness(now_us: int) -> void:
	for uuid: String in _relay_peers.keys():
		if not _direct_active or _adapter.status().route != "mesh":
			_ready_since.erase(uuid)
			continue
		var channel: int = _direct.channel_instance_id(uuid, _packet_limit)
		var silent: SilentRoute = _silent_channels.get(uuid)
		var needs_proof: bool = silent != null and channel == silent.channel
		if channel == 0 or (needs_proof and silent.confirmed_at < 0):
			_ready_since.erase(uuid)
			continue
		var ready: Dictionary = _ready_since.get(uuid, { })
		if ready.get("channel") != channel:
			ready = { "since": now_us, "channel": channel }
			_ready_since[uuid] = ready
		var fresh: bool = not needs_proof or now_us - silent.confirmed_at < _options.direct_silence_us
		var relay_quiet: bool = now_us - _relay.last_received_us(uuid) >= _options.direct_silence_us
		var relay_held: bool = now_us - int(_relay_since.get(uuid, now_us)) >= _options.direct_silence_us * 3
		var carried: bool = _resume_carried.has(uuid) and _has_pending(uuid)
		if (
			fresh and now_us - int(ready.since) >= _options.restore_after_us and not _relay.has_pending_for(uuid) \
					and not carried
			and (relay_quiet or relay_held)
		):
			_direct_proof_us[uuid] = now_us
			_resume_carried.erase(uuid)
			_relay_peers.erase(uuid)
			_relay_since.erase(uuid)
			_unavailable_since.erase(uuid)
			_ready_since.erase(uuid)
			_silent_channels.erase(uuid)


func _queue_relay_or_probe(uuid: String, packet: Peer.Packet, readiness: int, now_us: int, probes: Array[Peer.Packet]) -> int:
	var silent: SilentRoute = _silent_channels.get(uuid) if _options.probe_silent_channels else null
	if silent == null or readiness != Code.OK or _direct.channel_instance_id(uuid) != silent.channel:
		return _relay.enqueue_batch([packet])
	var report: PackedByteArray = Codec.quality_token(packet.bytes, Protocol.Kind.QUALITY_REPORT)
	var pending: bool = not silent.token.is_empty() and now_us - silent.sent_at < _options.direct_silence_us
	if not report.is_empty() and pending and not silent.retry_bytes.is_empty():
		# Retry the outstanding report while ordinary reports keep flowing over relay. The
		# original dispatch time remains the proof freshness anchor.
		var retry_code: int = _relay.enqueue_batch([packet])
		if retry_code == Code.OK:
			probes.append(Peer.Packet.new(silent.retry_to.duplicate(), silent.retry_bytes.duplicate()))
			silent.report_on_relay = true
		return retry_code
	if not report.is_empty() and silent.report_on_relay and not pending and silent.sent_at != now_us:
		# A matching reply can prove the outbound direction only if this report never uses relay.
		silent.report_on_relay = false
		silent.token.clear()
		silent.sent_at = now_us
		silent.retry_to = packet.to.duplicate()
		silent.retry_bytes = packet.bytes.duplicate()
		probes.append(packet)
		return Code.OK
	var code: int = _relay.enqueue_batch([packet])
	if code == Code.OK:
		if not report.is_empty():
			silent.report_on_relay = true
		elif not Codec.quality_token(packet.bytes, Protocol.Kind.QUALITY_REPLY).is_empty():
			probes.append(packet)
	return code


func _observe_probes(now_us: int, probes: Array[Peer.Packet], sent: int, observed_clear_us: int) -> void:
	var accepted: Dictionary = { }
	for uuid: String in _silent_channels:
		var silent: SilentRoute = _silent_channels[uuid]
		if not silent.token.is_empty() and now_us - silent.sent_at < _options.direct_silence_us \
				and _direct.accepted_quality_reply(uuid, silent.channel, silent.token):
			# The reply arrived after the last drained direct poll and after the probe was sent.
			# Anchor freshness at that lower bound so a delayed poll cannot extend a stale proof.
			silent.confirmed_at = maxi(observed_clear_us, silent.sent_at)
			accepted[uuid] = silent.token.duplicate()
			silent.token.clear()
			silent.retry_to.clear()
			silent.retry_bytes.clear()
	for index: int in sent:
		var probe: Peer.Packet = probes[index]
		var uuid: String = _membership.uuid_for_remote_identity(probe.to)
		var silent: SilentRoute = _silent_channels[uuid]
		var report: PackedByteArray = Codec.quality_token(probe.bytes, Protocol.Kind.QUALITY_REPORT)
		if (
			not report.is_empty() and silent.token.is_empty() and _direct.sent_channel_instance_id(uuid) == silent.channel \
					and accepted.get(uuid) != report
		):
			silent.token = report
			silent.sent_at = now_us


## True while any fixed peer can still receive a direct original.
func _has_direct_destination() -> bool:
	for uuid: String in _membership.roster():
		if uuid == _membership.local_uuid() or _relay_peers.has(uuid):
			continue
		return true
	return false


## A measured local service gap that the previous poll observed means this page was suspended;
## buffered direct receipts cannot vouch for the link. Enter relay for every fixed peer so the first
## post-resume originals leave over relay. A peer without a live direct channel has no direct route
## to protect, so it enters relay without a silence watch. An unread/blocked interval is excluded by
## the caller.
func _activate_after_resume() -> void:
	if not _direct_active or _adapter.status().route != "mesh" or _failure != Code.OK:
		return
	for uuid: String in _membership.roster():
		if uuid == _membership.local_uuid() or _relay_peers.has(uuid):
			continue
		var channel: int = _direct.channel_instance_id(uuid)
		_activate_relay(uuid, "local_service_gap")
		_resume_carried[uuid] = true
		if channel != 0:
			_silent_channels[uuid] = SilentRoute.new(channel)
		_unavailable_since.erase(uuid)
		_direct_since.erase(uuid)


## Every fixed-roster peer needs a silence clock, not only the peers that happen to have a queued
## send. A pause can start while the local page has nothing to send, and the later send would
## restart the clock at resume instead of measuring the silence.
func _arm_direct_watches(now_us: int) -> void:
	if not _direct_active or _options.direct_silence_us <= 0 or _adapter.status().route != "mesh":
		return
	for uuid: String in _membership.roster():
		if uuid == _membership.local_uuid() or _relay_peers.has(uuid):
			continue
		var channel: int = _direct.channel_instance_id(uuid)
		if channel == 0:
			continue
		var watch: Dictionary = _direct_since.get(uuid, { })
		if watch.get("channel") == channel:
			continue
		_direct_since[uuid] = { "since": now_us, "channel": channel }


func _observe_direct_silence(now_us: int, unobserved: bool = false) -> void:
	if not _direct_active or _direct_since.is_empty():
		return
	# An unobserved interval proves nothing about any peer: a retained inbound packet stopped
	# the adapter reading the socket, and the poll that clears it is just as blind. Restart
	# every watch instead of counting that time as silence. A peer already sending on relay is
	# still evidence for the return route; activate it once the relay half-window elapses.
	if unobserved:
		var relay_due: Array[String] = []
		for uuid: String in _direct_since.keys():
			var watch: Dictionary = _direct_since[uuid]
			var relay_last: int = _relay.last_received_us(uuid)
			var channel: int = _direct.channel_instance_id(uuid)
			# A peer already sending over relay needs the return route, even when it still
			# reaches us directly. Continuous traffic keeps the latest receipt fresh, so
			# measure from the first receipt after the watch lost the direct socket.
			if (_relay_return_open(uuid, now_us) and relay_last >= 0 and channel != 0 and channel == watch.get("channel") and now_us - relay_last <= _options.direct_silence_us):
				var relay_since: int = int(watch.get("relay_since", now_us))
				if now_us - relay_since >= ((_options.direct_silence_us + 1) >> 1):
					relay_due.append(uuid)
				else:
					watch["relay_since"] = relay_since
			else:
				watch.erase("relay_since")
				watch["since"] = now_us
		for uuid: String in relay_due:
			var watch: Dictionary = _direct_since.get(uuid, { })
			var channel: int = _direct.channel_instance_id(uuid)
			if channel == 0 or _failure != Code.OK or channel != watch.get("channel"):
				_direct_since.erase(uuid)
				continue
			_activate_relay(uuid, "receive_silence")
			_silent_channels[uuid] = SilentRoute.new(channel)
			_unavailable_since.erase(uuid)
			_direct_since.erase(uuid)
		return
	for uuid: String in _direct_since.keys():
		var watch: Dictionary = _direct_since[uuid]
		if not _silence_due(uuid, watch.since, now_us):
			continue
		var channel: int = _direct.channel_instance_id(uuid)
		if channel == 0 or _failure != Code.OK:
			continue
		if channel != watch.channel:
			# The SDK installed a new channel during the receive window.
			_direct_since.erase(uuid)
			continue
		if _relay_return_due(uuid, now_us):
			_activate_relay(uuid, "relay_return")
		else:
			_activate_relay(uuid, "receive_silence")
		_silent_channels[uuid] = SilentRoute.new(channel)
		_unavailable_since.erase(uuid)
		_direct_since.erase(uuid)


func _wait_for_receive(uuid: String, now_us: int) -> bool:
	if not _direct_since.has(uuid):
		return false
	var watch: Dictionary = _direct_since[uuid]
	var already_waited: bool = watch.erase("waited")
	if not _silence_due(uuid, watch.since, now_us, not already_waited):
		return false
	watch["waited"] = true
	return true


## A fresh promotion suppresses reciprocal re-activation while the peer drains its relay.
func _relay_return_open(uuid: String, now_us: int) -> bool:
	var proof: int = _direct_proof_us.get(uuid, -1)
	return proof < 0 or now_us - proof >= _options.direct_silence_us * 4


## True when a peer's recent relay traffic needs the return route before a second silence window.
func _relay_return_due(uuid: String, now_us: int) -> bool:
	if not _relay_return_open(uuid, now_us):
		return false
	var relay_last: int = _relay.last_received_us(uuid)
	if relay_last < 0:
		return false
	var age_us: int = now_us - relay_last
	return age_us >= ((_options.direct_silence_us + 1) >> 1) and age_us <= _options.direct_silence_us


func _silence_due(uuid: String, since_us: int, now_us: int, wait_for_incoming: bool = false) -> bool:
	var last_direct: int = _direct.last_received_us(uuid)
	var elapsed_us: int = now_us - maxi(since_us, last_direct)
	var silence_us: int = _options.direct_silence_us
	if elapsed_us >= silence_us:
		return true
	if _relay_return_due(uuid, now_us):
		return true
	# A peer already sending on relay needs the return route before a second full silence window elapses.
	return (
		last_direct >= since_us and elapsed_us >= ((silence_us + 1) >> 1) and (_relay.last_received_us(uuid) > last_direct or (wait_for_incoming and _relay.may_receive_from(uuid)))
	)
