extends RefCounted

# Value: protects=confirmed history in long independent meshes; fails_when=asymmetric delivery corrupts or rewrites a certified row;
# why_new=short differential schedules and two-peer sustained tests miss repeated queue reuse across independently delayed routes
const Fixture = preload("res://tests/unit/test_peer_session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const Reference = preload("res://tests/oracle/reference_game.gd")

const RING: int = 128
const WINDOW: int = 8
const TARGET: int = 400
const CUTS: Array[int] = [140, 280]
const CUT_TICKS: int = 20
const HEAL_TICKS: int = 36
const TICK_US: int = 10000
const MAX_LAG: int = 2

var fixture: RefCounted = Fixture.new()
var mesh: Dictionary
var limits: T.Limits = T.Limits.new()
var delays: Array[int] = []
var links: Array[Vector2i] = []
var slots_by_identity: Dictionary = { }
var peers: Array[Peer] = []
var network: Array[Dictionary] = []
var receipts: Array[Array] = []
var confirmed: PackedInt32Array = PackedInt32Array()
var checked: Array[int] = []
var pending: Array[Dictionary] = []
var reference_rows: Array[PackedByteArray] = []
var reference_states: Array[PackedByteArray] = []
var stalled: PackedInt32Array = PackedInt32Array()
var speculative: PackedInt32Array = PackedInt32Array()
var interruptions: Dictionary = { }
var resumes: Dictionary = { }
var drops: Dictionary = { }
var duplicated: Dictionary = { }
var last_delivery: Dictionary = { }
var reordered: Dictionary = { }
var cut_stalls: int = 0
var cut_prefix: int = 0
var rollback_count: int = 0
var tick: int = 0
var seed: int = 0


func cases() -> PackedStringArray:
	return PackedStringArray(["peers_2", "peers_3", "peers_4", "peers_5", "peers_6", "peers_7", "peers_8"])


func run_case(name: String, context: RefCounted) -> void:
	seed = context.seed
	var count: int = name.get_slice("_", 1).to_int()
	limits.player_count = count
	limits.input_width = 4
	for sender: int in count:
		slots_by_identity[fixture._id(sender).hex_encode()] = sender
		delays.append((sender + 2) % 3)
		for target: int in count:
			if sender != target:
				links.append(Vector2i(sender, target))
	for _peer: int in count:
		receipts.append(delays.duplicate())
		for slot: int in count:
			receipts[-1][slot] -= 1
		confirmed.append(-1)
		checked.append(0)
		stalled.append(0)
		speculative.append(0)
		pending.append({ })
	_build_reference(count)
	var lifecycle: L.Options = L.Options.new()
	lifecycle.disconnect_notify_us = 100 * 1000
	lifecycle.disconnect_timeout_us = 1000 * 1000
	mesh = fixture._build(context, count, 0, false, RING, true, false, WINDOW, lifecycle, 60, 0, null, RING, 0, false, delays)
	peers.assign(mesh.peers)
	for service_tick: int in range(1, TARGET + 100):
		tick = service_tick
		if not _service(context):
			break
		if checked.min() >= TARGET:
			break
	context.equal(checked.min() >= TARGET, true, _label(0, "every peer certifies three complete ring wraps"))
	context.equal(drops.size(), links.size(), "every directed link drops traffic")
	context.equal(duplicated.size(), links.size(), "every directed link delivers a bounded duplicate burst")
	context.equal(reordered.size(), links.size(), "every directed link delivers an older input after a newer one")
	context.equal(rollback_count > count, true, "late changing inputs perform real rollback")
	_finish_evidence(context)
	context.finish()


func _finish_evidence(context: RefCounted) -> void:
	for receiver: int in peers.size():
		var reports: Dictionary = peers[receiver].network_status().checksums.verified_reports
		var minimum_reports: int = 6
		for sender: int in peers.size():
			if sender != receiver:
				var remote: String = fixture._id(sender).hex_encode()
				minimum_reports = mini(minimum_reports, reports.get(remote, 0))
		context.equal(minimum_reports >= 4, true, _label(receiver, "compares at least four checksums on every incoming route"))
		context.equal(speculative[receiver] > 0, true, _label(receiver, "observes speculative differences before correction"))
	# Keep the trial's counters beside its exact byte evidence without using a gameplay frame ID.
	var summary: PackedInt32Array = PackedInt32Array([tick, rollback_count])
	summary.append_array(PackedInt32Array(checked))
	summary.append_array(speculative)
	context.state((TARGET + 100) * peers.size(), summary.to_byte_array())


func _sample(frame: int, slot: int) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray([0, 0, 0, 0])
	if frame >= 0:
		result.encode_u32(0, ((frame + 1) * (9317 + 137 * slot) + (slot + 1) * 377 + (seed & 65535)) & 0xffffffff)
	return result


func _build_reference(count: int) -> void:
	var reference: RefCounted = Reference.new(count, 2)
	for frame: int in TARGET + 100:
		var row: PackedByteArray = PackedByteArray()
		var inputs: Array[Dictionary] = []
		for slot: int in count:
			var bytes: PackedByteArray = _sample(frame - delays[slot], slot)
			row.append_array(bytes)
			inputs.append({ "player": slot, "bytes": bytes.hex_encode(), "status": "confirmed" })
		reference.advance(inputs)
		reference_rows.append(row)
		reference_states.append(reference.bytes())


func _service(context: RefCounted) -> bool:
	var clock: int = tick * TICK_US
	var cut: Vector2i = _affected_link(0, CUT_TICKS)
	if tick in CUTS:
		cut_stalls = stalled[cut.y]
		cut_prefix = peers[cut.y].status().current_frame + WINDOW + 1
	for index: int in peers.size():
		var peer: Peer = peers[index]
		var frame: int = peer.status().current_frame
		var result: Driver.StepResult = peer.step(clock, [Driver.LocalInput.new(index, frame, _sample(frame, index))])
		if result.code not in [Types.Code.OK, Types.Code.PREDICTION_STALL]:
			context.equal(result.code, Types.Code.OK, _label(index, "successful step or prediction stall"))
			return false
		var stalled_step: bool = result.code == Types.Code.PREDICTION_STALL
		context.equal(result.frame_before, frame, _label(index, "step starts at current frame"))
		context.equal(result.frame_after, frame + int(not stalled_step), _label(index, "stall leaves the frame unchanged"))
		if stalled_step:
			stalled[index] += 1
		receipts[index][index] = frame + delays[index]
		if not _observe(context, index):
			return false
	if not _queue(context, cut, _affected_link(CUT_TICKS, HEAL_TICKS + 1)):
		return false
	var kept: Array[Dictionary] = []
	# Visit newest entries first so a fresh overlapping row can precede older copies.
	for index: int in range(network.size() - 1, -1, -1):
		var packet: Dictionary = network[index]
		if packet.link == cut:
			continue
		if packet.due > tick:
			kept.append(packet)
			continue
		if not _deliver(context, packet, clock):
			return false
	kept.reverse()
	network = kept
	if not _drain_events(context):
		return false
	_check_recovery(context)
	return true


func _queue(context: RefCounted, cut: Vector2i, healing: Vector2i) -> bool:
	for packet: Dictionary in fixture._drain(mesh):
		var link: Vector2i = Vector2i(packet.from, packet.to)
		var decoded: T.Result = Codec.decode(packet.bytes, limits)
		if decoded.code != T.Code.OK:
			context.equal(decoded.code, T.Code.OK, _label(link.x, "outbox packet decodes"))
			return false
		var message: T.Message = decoded.message
		var rotating_loss: bool = message.kind == T.Kind.INPUT and tick % 3 == 0 and link == links[(tick / 3) % links.size()]
		if link == cut or (rotating_loss and link != healing):
			if message.kind == T.Kind.INPUT:
				drops[link] = true
			continue
		var lag: int = (tick + 2 * link.x + link.y) % (MAX_LAG + 1)
		var copies: int = 1
		if message.kind == T.Kind.INPUT and link == links[tick % links.size()]:
			copies = 4
		network.append({ "link": link, "sent": tick, "due": tick + lag, "copies": copies, "bytes": packet.bytes, "message": message })
	var network_bound: int = 8 * links.size() * (MAX_LAG + 1)
	context.equal(network.size() <= network_bound, true, _label(0, "bounded transport queue"))
	return network.size() <= network_bound


func _drain_events(context: RefCounted) -> bool:
	for index: int in peers.size():
		for event: Dictionary in peers[index].drain_events():
			if event.kind in ["network_interrupted", "network_resumed"]:
				var remote: PackedByteArray = event.get("peer", PackedByteArray())
				var sender: int = slots_by_identity.get(remote.hex_encode(), -1)
				if sender < 0 or sender == index:
					context.equal(false, true, _label(index, "lifecycle event identifies an actual remote peer"))
					return false
				var observations: Dictionary = interruptions if event.kind == "network_interrupted" else resumes
				observations[Vector2i(sender, index)] = tick
			elif event.kind not in ["inputs_received", "input_delay_recommendation", "wait_recommendation"]:
				context.equal(event.kind, "inputs_received", _label(index, "no terminal or unexpected event"))
				return false
		peers[index].drain_transitions()
	return true


func _deliver(context: RefCounted, packet: Dictionary, clock: int) -> bool:
	var link: Vector2i = packet.link
	var message: T.Message = packet.message
	if message.kind == T.Kind.INPUT:
		var original: PackedByteArray = PackedByteArray()
		for frame: int in range(message.start_frame, message.start_frame + message.frame_count):
			original.append_array(_sample(frame - delays[link.x], link.x))
		context.bytes_equal(message.data, original, message.start_frame, _label(link.y, "original flight from peer %d" % link.x))
		if message.data != original:
			return false
		var prior_delivery: int = last_delivery.get(link, 0)
		if packet.sent < prior_delivery:
			reordered[link] = true
		last_delivery[link] = maxi(prior_delivery, packet.sent)
	for _copy: int in packet.copies:
		var code: int = peers[link.y].receive(packet.bytes, fixture._id(link.x), clock)
		if code != I.Code.OK:
			context.equal(code, I.Code.OK, _label(link.y, "receive scheduled packet from %d" % link.x))
			return false
		if message.kind == T.Kind.INPUT:
			var last: int = message.start_frame + message.frame_count - 1
			var prior: int = receipts[link.y][link.x]
			if message.start_frame <= prior + 1:
				receipts[link.y][link.x] = maxi(last, prior)
		if not _observe(context, link.y):
			return false
	if packet.copies > 1:
		duplicated[link] = true
	return true


func _observe(context: RefCounted, index: int) -> bool:
	var peer: Peer = peers[index]
	var status: Types.Status = peer.status()
	var frontier: int = status.confirmed_frame
	var received: int = receipts[index].min()
	var max_ahead: int = WINDOW if frontier == -1 else WINDOW - 1
	if frontier < confirmed[index] or frontier > received or status.current_frame - frontier - 1 > max_ahead:
		context.equal(false, true, _label(index, "confirmation %d receipt %d previous %d current %d" % [frontier, received, confirmed[index], status.current_frame]))
		return false
	confirmed[index] = frontier
	var eligible: int = mini(frontier, status.current_frame - 1)
	if status.pending_rollback_frame >= 0:
		eligible = mini(eligible, status.pending_rollback_frame - 1)
	var commands: Array[Dictionary] = mesh.games[index].requests
	for command: Dictionary in commands:
		if command.kind == "load":
			rollback_count += 1
		if command.kind != "advance":
			continue
		var frame: int = command.frame
		var row: PackedByteArray = PackedByteArray()
		for input: Dictionary in command.inputs:
			row.append_array(String(input.bytes).hex_decode())
		var state: PackedByteArray = String(command.state_bytes).hex_decode()
		if frame < checked[index]:
			context.bytes_equal(row, reference_rows[frame], frame, _label(index, "immutable input row"))
			context.bytes_equal(state, reference_states[frame], frame, _label(index, "immutable game state"))
		else:
			if frame > eligible and (row != reference_rows[frame] or state != reference_states[frame]):
				speculative[index] += 1
			pending[index][frame] = [row, state]
	commands.clear()
	while checked[index] <= eligible:
		var frame: int = checked[index]
		var callbacks: Array = pending[index].get(frame, [])
		var exported: Types.FrameInputs = peer.confirmed_inputs(frame)
		if callbacks.is_empty() or exported == null:
			context.equal(false, true, _label(index, "confirmed frame %d remains available before eviction" % frame))
			return false
		var actual: PackedByteArray = PackedByteArray()
		for slot: int in peers.size():
			actual.append_array(exported.read(slot).bytes)
		context.bytes_equal(actual, reference_rows[frame], frame, _label(index, "confirmed input export"))
		context.bytes_equal(callbacks[0], reference_rows[frame], frame, _label(index, "applied original input row"))
		context.bytes_equal(callbacks[1], reference_states[frame], frame, _label(index, "canonical confirmed state"))
		context.state(index + frame * peers.size(), callbacks[0] + callbacks[1])
		pending[index].erase(frame)
		checked[index] += 1
	if pending[index].size() > WINDOW:
		context.equal(pending[index].size() <= WINDOW, true, _label(index, "bounded uncertified history"))
		return false
	return true


func _affected_link(offset: int, duration: int) -> Vector2i:
	for index: int in CUTS.size():
		var start: int = CUTS[index] + offset
		if tick >= start and tick < start + duration:
			return links[index * (links.size() - 1)]
	return Vector2i(-1, -1)


func _check_recovery(context: RefCounted) -> void:
	for index: int in CUTS.size():
		if tick != CUTS[index] + CUT_TICKS + HEAL_TICKS:
			continue
		var link: Vector2i = links[index * (links.size() - 1)]
		var cut_start: int = CUTS[index]
		var heal_start: int = cut_start + CUT_TICKS
		var interruption: int = interruptions.get(link, -1)
		var resume: int = resumes.get(link, -1)
		context.equal(interruption >= cut_start and interruption < heal_start, true, _label(link.y, "cut publishes interruption on its own link"))
		context.equal(resume >= heal_start and resume <= tick and resume > interruption, true, _label(link.y, "resume follows the cut during healing"))
		context.equal(stalled[link.y] > cut_stalls, true, _label(link.y, "cut reaches prediction stall"))
		context.equal(checked.min() >= cut_prefix, true, _label(link.y, "healing certifies %d of %d required rows" % [checked.min(), cut_prefix]))


func _label(index: int, claim: String) -> String:
	return "seed=%d peers=%d tick=%d peer=%d %s" % [seed, limits.player_count, tick, index, claim]
