class_name FortressPeerDrop
extends RefCounted

## The coordinated drop of the departed peers of one mesh. When more than one
## survivor is left, the survivors agree the frame that every one of them can
## still freeze before any of them freezes the departed slot, and they certify
## the value they freeze on. The peer session owns the transport, the simulation
## and the publication; this class owns the agreement state and the decisions
## it makes.
##
## The barrier follows the pinned source's prepare, retained-input inventory,
## all-survivor certificate and irreversible commit. The cut includes every
## exposed confirmed frontier and every departed-slot actual receipt. This tier
## certifies only complete retained history; missing rows are transferred from one complete-history donor before certification.
##
## Every field that decides the agreement is derived locally. The wire carries
## the operation identity, the survivor roster's digest and the frozen value,
## but the target set, the eras, the roster and the coordinator are re-derived,
## so a peer cannot move the agreed frame or the certified value with a message
## of its own, and a proposal whose roster the receiver cannot reproduce never
## joins the agreement. Finished operations are journaled, so a replayed or
## stale proposal is refused outright.

enum Phase {
	PREPARE = 1,
	REPORT = 2,
	BACKFILL = 3,
	COMMIT = 4,
	ABORT = 5,
}
enum Stage {
	NONE = 0,
	INVENTORY = 1,
	READY = 2,
	COMMITTED = 3,
	NEEDS_VALUE = 4,
	HISTORY = 5,
}
enum Role {
	FOLLOWER = 0,
	PROPOSER = 1,
}
enum Abort {
	SUPERSEDED = 1,
	MISSING_HISTORY = 2,
	CONFLICTING_HISTORY = 3,
	PARTICIPANT_LOST = 4,
	TIMEOUT = 5,
	GENERATION_CHANGED = 6,
	RESOURCE_LIMIT = 7,
	MISSING_WITNESS = 8,
}
const PENDING: String = "pending"
const COMMITTED: String = "committed"
const FAILED: String = "failed"
const RETRY_US: int = 50000
## The closed-operation journal's hard cap: one entry per supported member,
## evicting the oldest beyond it, like the pinned source's bounded deque.
const CLOSED_JOURNAL_CAP: int = 8
## A committed operation whose participant set broke retries its shared
## termination signal for this long before ending the match (#425 review).
const BROKEN_ABORT_US: int = 3 * RETRY_US
## A committed follower repeats its own confirmation for this long, so one
## lost follower-to-follower report cannot leave a healthy operation open.
const CONFIRM_BROADCAST_US: int = 3 * RETRY_US
## The frozen value travels in bounded chunks.
const CHUNK_BYTES: int = 1024
const MAX_CHUNKS: int = 64
## A digest is never zero, so a prepare that carries one is the final candidate.
const DIGEST_MASK: int = 0x3fffffffffffffff
const FNV_OFFSET: int = 0x14650fb0739d0383
const FNV_PRIME: int = 1099511628211
const History = preload("res://addons/fortress_rollback/core/peer_drop_history.gd")
const Transfer = preload("res://addons/fortress_rollback/core/peer_drop_transfer.gd")
const Inventory = preload("res://addons/fortress_rollback/core/peer_drop_inventory.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")


class Barrier:
	extends RefCounted
	var index: int = -1
	var slots: PackedInt32Array = PackedInt32Array()
	var generations: PackedInt32Array = PackedInt32Array()
	var operation: int = 0
	var coordinator: int = 0
	var coordinator_generation: int = 0
	var target_set_digest: int = 0
	## The survivor roster's digest, derived once when the barrier opened: the
	## full fixed roster without its departed members, in slot order. Every
	## survivor derives the same set, so a proposal whose carried roster the
	## receiver cannot reproduce never joins the agreement.
	var roster_digest: int = 0
	var role: int = Role.FOLLOWER
	var cut: int = -1
	var upper: int = -1
	var lower: int = -1
	var available_through: int = -1
	var digest: int = 0
	var value: PackedByteArray = PackedByteArray()
	var state: String = PENDING
	var receipts: Dictionary = { }
	var answers: Dictionary = { }
	var certificates: Dictionary = { }
	var acknowledged: Dictionary = { }
	## Commit confirmations are retained even when they arrive before this
	## follower applies the COMMIT: every participant certified the same value
	## before the proposer committed, so an early confirmation is still the
	## confirmation of this operation (#425).
	var commit_acks: Dictionary = { }
	var participants: PackedStringArray = PackedStringArray()
	var chunks: Dictionary = { }
	var chunk_count: int = 0
	var certified: bool = false
	var adopted: bool = false
	## The barrier controls' per-operation retransmission journal: one
	## accepted-send record per live destination. The hard cap is the fixed
	## membership, so no message is journaled twice; the overflow policy is
	## eviction of departed members, whose entries can never authorize another
	## retry. The donor transfer keeps its own structurally bounded journals.
	var sent_to: Dictionary = { }
	var started_us: int = 0
	var chunk_budget: int = 0
	var history: History = History.new()
	var ready_receipts: Dictionary = { }
	## An automatic timeout departure needs an independent witness before the
	## certificate commits; goodbye and explicit departures keep their path.
	var automatic: bool = false
	## Whether this survivor's own endpoint for the target latched a departure.
	var witnessed: bool = false
	## A committed operation whose participant set broke. The survivor holds the
	## match and retries the shared termination signal until `broken_at` expires.
	var broken: bool = false
	var broken_at: int = 0
	## When this survivor applied the COMMIT, so it can repeat its confirmation
	## for a bounded window without waiting for a duplicate COMMIT.
	var committed_at: int = 0
	## Bounded replies to a peer's repeated confirmation. Without a cap, two
	## confirmed followers would answer each other's replies forever.
	var confirmation_replies: Dictionary = { }
	## True when this follower's confirmation publication was refused. The
	## service loop retries only the refused links until they accept it.
	var confirmation_failed: bool = false
	## Survivors that acknowledged this broken operation's participant-loss
	## abort. The sender keeps retrying until every live participant replies or
	## the bounded window expires.
	var abort_acks: Dictionary = { }
	## Prepare messages this survivor refused because the sender did not own the
	## coordination, named another operation or carried an unreproducible
	## roster. The live foreign-proposal witness reads the count and the last
	## refused cut/digest as its delivery receipt; the agreement is otherwise
	## untouched.
	var refused_proposals: int = 0
	var refused_cut: int = -1
	var refused_digest: int = 0
	var refused_reason: String = ""


var _departed: Dictionary = { }
var _dropped: Dictionary = { }
var _barriers: Dictionary = { }
var _prepares: Dictionary = { }
## The closed-operation journal: the full identity of every finished operation.
## A replayed proposal or value of a closed operation is refused instead of
## re-opening it, while commits and acknowledgements stay answerable.
var _closed: Array[String] = []


## Forget every departure and barrier; a fresh session starts empty.
func reset() -> void:
	_departed.clear()
	_dropped.clear()
	_barriers.clear()
	_prepares.clear()
	_closed.clear()


## A dropped peer left the match and its slot is frozen at an agreed frame.
func is_dropped(key: String) -> bool:
	return _dropped.has(key)


## A departed peer left the match; a dropped peer is gone and frozen.
func is_gone(key: String) -> bool:
	return _dropped.has(key) or _departed.has(key)


## The frame a dropped peer's slots are frozen at.
func freeze_frame(key: String) -> int:
	return _dropped[key].frame if _dropped.has(key) else -1


## True while a coordinated drop still waits for the survivors.
func pending() -> bool:
	for key: String in _barriers.keys():
		if _barriers[key].state == PENDING or _barriers[key].broken:
			return true
	return false


## Receipt gossip cannot expose another confirmed frame while its drop cut is held.
func confirmation_ceiling() -> int:
	var ceiling: int = 2147483647
	for key: String in _barriers:
		var active: Barrier = _barriers[key]
		if active.state == PENDING:
			ceiling = mini(ceiling, active.upper)
	return ceiling


## The barrier of a departed peer, or null when it has none.
func barrier(key: String) -> Barrier:
	return _barriers.get(key, null)


## True when the departed peer has a coordinated drop barrier.
func has_barrier(key: String) -> bool:
	return _barriers.has(key)


## A peer went silent. The survivors agree the frozen frame before they freeze it.
func observed(host: Variant, index: int, reason: Variant = 0) -> bool:
	if host._lifecycle.disconnect_behavior != L.Disconnect.CONTINUE:
		host._core.terminate(Types.Code.PROTOCOL_FAILED)
		return false
	var key: String = host._ids[index].hex_encode()
	if is_gone(key):
		return true
	var broken: Array[Barrier] = _broken_commits(host, key)
	if not broken.is_empty():
		# Every committed operation that still lacks this participant's
		# confirmation is broken by its departure. The certified freezes stay:
		# closing an operation never rewrites one (#425).
		_departed[key] = true
		for barrier: Barrier in broken:
			_break_commit(host, barrier)
		return false
	_departed[key] = true
	_exclude_simultaneous_departure(host, key)
	var slots: PackedInt32Array = host._slots_by_peer[index]
	var upper: int = host._core.status().confirmed_frame
	var lower: int = host._core.rollback_floor()
	var receipts: Dictionary = Inventory.capture(host._core, slots)
	var last_survivor: bool = _live_survivors(host) == 0
	if reason is String and reason == "timeout" and not last_survivor:
		var quorum: Dictionary = _automatic_quorum(host, index)
		if not quorum["met"]:
			# An automatic timeout departure must not stage a certificate while a
			# strict majority of the membership epoch is unreachable: a split mesh
			# would otherwise stage complementary freezes toward divergent
			# histories. The one-member certificate keeps the pinned last-survivor
			# freeze, and goodbye departures keep their explicit path
			# (wallstop/fortress-rollback#385).
			host._publish_event(
				{
					"kind": "peer_drop_unconfirmed",
					"peer": host._ids[index].duplicate(),
					"reason": "missing_quorum",
					"reachable": quorum["reachable"],
					"membership": quorum["membership"],
				}
			)
			host._core.terminate(Types.Code.PROTOCOL_FAILED)
			return false
	if last_survivor:
		upper = maxi(upper, Inventory.highest(receipts))
		if host._config.max_prediction_frames == 0:
			# Lockstep keeps no rollback history, so its floor is the current
			# frame while the confirmed frontier is the valid cut. The freeze
			# still needs the departed row at that cut, which `covers` checks.
			lower = mini(lower, upper)
	if upper < lower or (last_survivor and not Inventory.covers(receipts, slots, lower, upper)):
		# An incomplete retained interval cannot authorize a grouped freeze.
		host._publish_event({ "kind": "peer_drop_unconfirmed", "peer": host._ids[index].duplicate(), "reason": "missing_history" })
		host._core.terminate(Types.Code.PROTOCOL_FAILED)
		return false
	if last_survivor:
		# A one-member certificate still preserves every accepted target input.
		return _freeze(host, index, upper, PackedByteArray(), false)
	var barrier: Barrier = Barrier.new()
	barrier.index = index
	barrier.automatic = reason is String and reason == "timeout"
	barrier.witnessed = _witnessed(host, index)
	for identity: PackedByteArray in host._ids:
		if not is_gone(identity.hex_encode()):
			barrier.participants.append(identity.hex_encode())
	barrier.slots = slots
	barrier.generations = _generations(host, index)
	barrier.operation = _sequence(barrier.generations)
	barrier.role = Role.PROPOSER if _proposes(host, index) else Role.FOLLOWER
	barrier.cut = upper
	barrier.upper = upper
	barrier.lower = lower
	barrier.started_us = host._now
	barrier.coordinator = _lowest_slot(host, index)
	barrier.coordinator_generation = _era_of_slot(host, barrier.coordinator)
	barrier.target_set_digest = _target_digest(barrier.slots, barrier.generations)
	barrier.roster_digest = live_roster_digest(host)
	barrier.receipts = receipts
	barrier.chunk_budget = Transfer.budget(host, barrier.slots.size())
	barrier.available_through = _available_through(host, barrier)
	_barriers[key] = barrier
	host._publish_event({ "kind": "peer_drop_pending", "peer": host._ids[index].duplicate(), "frame": upper })
	if _prepares.has(key):
		# The proposer reached this survivor before it observed the departure itself.
		var stored: Dictionary = _prepares[key]
		_prepares.erase(key)
		_receive_prepare(host, int(stored["sender"]), key, barrier, stored["event"])
	return true


## Two targets observed gone in one service turn cannot certify a roster that
## still names the other target: neither target could have answered before the
## turn ended. Rebuild a barrier opened in this same turn before a digest or
## certified value exists, discarding pre-digest responses sent under the old
## roster, so joint barriers derive the surviving roster; a late lost participant
## still fails closed.
func _exclude_simultaneous_departure(host: Variant, gone: String) -> void:
	for barrier_key: String in _barriers.keys():
		var barrier: Barrier = _barriers[barrier_key]
		if barrier.state != PENDING or barrier.broken or barrier.started_us != host._now:
			continue
		if not barrier.participants.has(gone):
			continue
		if barrier.certified or barrier.digest != 0:
			continue
		# A prepare can already have been sent and answered under the old roster.
		# Discard every pre-digest response so the corrected roster re-collects it.
		barrier.answers.clear()
		barrier.certificates.clear()
		barrier.ready_receipts.clear()
		barrier.commit_acks.clear()
		barrier.acknowledged.clear()
		barrier.confirmation_replies.clear()
		barrier.chunks.clear()
		barrier.chunk_count = 0
		barrier.value = PackedByteArray()
		barrier.adopted = false
		barrier.history = History.new()
		var participants: PackedStringArray = PackedStringArray()
		for index: int in range(host._ids.size()):
			var identity: String = host._ids[index].hex_encode()
			if not is_gone(identity):
				participants.append(identity)
		barrier.participants = participants
		barrier.roster_digest = live_roster_digest(host)
		barrier.coordinator = _lowest_slot(host, barrier.index)
		barrier.coordinator_generation = _era_of_slot(host, barrier.coordinator)
		barrier.role = Role.PROPOSER if _proposes(host, barrier.index) else Role.FOLLOWER
		# A retry with the old roster is refused; resend the corrected prepare now.
		barrier.sent_to.clear()


## Drive the coordinated drops: propose, collect the survivor windows, certify and commit.
func service(host: Variant, now_us: int) -> void:
	for key: String in _barriers.keys():
		if host._core.status().lifecycle == Types.Lifecycle.TERMINATED:
			return
		var barrier: Barrier = _barriers[key]
		if barrier.broken:
			if now_us - barrier.broken_at >= BROKEN_ABORT_US:
				barrier.broken = false
				barrier.state = FAILED
				host._core.terminate(Types.Code.PROTOCOL_FAILED)
			else:
				_send(host, barrier, Phase.ABORT, Stage.NONE, Abort.PARTICIPANT_LOST, true)
			continue
		if barrier.state == COMMITTED:
			if barrier.role == Role.PROPOSER:
				if not _acknowledged_by_all(host, barrier):
					# The commit is irreversible, so it is retried until every survivor
					# acknowledges it. A lost commit must not leave a survivor behind.
					_retry(host, barrier, now_us, Phase.COMMIT)
			elif now_us - barrier.committed_at < CONFIRM_BROADCAST_US \
					and (barrier.confirmation_failed or not _commit_confirmed(host, barrier)):
				# Repeat this follower's own confirmation so one lost or
				# refused follower-to-follower report cannot strand a healthy
				# operation. A refused send retries only the refused links.
				if _send(host, barrier, Phase.REPORT, Stage.COMMITTED, 0, true):
					barrier.confirmation_failed = false
			continue
		if barrier.state != PENDING:
			continue
		if _participant_lost(barrier):
			_abort(host, barrier, Abort.PARTICIPANT_LOST)
			return
		if now_us - barrier.started_us >= host._lifecycle.drop_barrier_timeout_us:
			_fail(host, barrier, "timeout")
			continue
		var transfer: int = Transfer.service(self, host, barrier, now_us)
		if transfer != Types.Code.OK:
			_abort(host, barrier, Abort.MISSING_HISTORY if transfer == Types.Code.HISTORY_UNAVAILABLE else Abort.RESOURCE_LIMIT)
			continue
		if barrier.role == Role.PROPOSER:
			_drive_proposer(host, barrier, now_us)
		else:
			_drive_follower(host, barrier, now_us)


## A survivor prepared, answered, backfilled, committed or aborted a coordinated drop.
func received(host: Variant, index: int, event: Dictionary) -> void:
	var slots: PackedByteArray = event.get("slots", PackedByteArray())
	var peer_index: int = _peer_for(host, slots)
	if peer_index == -1:
		return
	var key: String = host._ids[peer_index].hex_encode()
	var barrier: Barrier = _barriers.get(key, null)
	var phase: int = int(event.get("phase", 0))
	if (phase == Phase.PREPARE or phase == Phase.BACKFILL) and _closed.has(_closed_key(event)):
		# A replayed proposal or value of an operation that already closed never
		# re-opens it; the pinned closed-operation journal refuses it outright,
		# before any local barrier state is consulted.
		return
	if barrier != null:
		if not _matches_identity(barrier, event):
			if phase == Phase.PREPARE:
				_refuse_prepare(barrier, event, "identity")
			return
		if barrier.state == PENDING and _participant_lost(barrier):
			_abort(host, barrier, Abort.PARTICIPANT_LOST)
			return
		if barrier.state == PENDING and host._now - barrier.started_us >= host._lifecycle.drop_barrier_timeout_us:
			# Expiry wins over a buffered phase, including an otherwise valid commit.
			_fail(host, barrier, "timeout")
			return
		if is_gone(host._ids[index].hex_encode()):
			return
		var coordinator_only: bool = phase in [Phase.PREPARE, Phase.COMMIT] or (phase == Phase.BACKFILL and int(event.get("stage", 0)) != Stage.HISTORY)
		if coordinator_only and not host._slots_by_peer[index].has(barrier.coordinator):
			# Only the survivor that owns the coordinated slot may propose.
			if phase == Phase.PREPARE:
				_refuse_prepare(barrier, event, "coordinator")
			return
		if (phase == Phase.BACKFILL or phase == Phase.COMMIT) \
				and int(event.get("participants_digest", 0)) != barrier.roster_digest:
			# A value or a commit whose carried roster the receiver cannot
			# reproduce is refused; a legitimate commit replay carries the same
			# frozen roster and stays answerable.
			return
	if is_dropped(key):
		# Only the committed handshake remains live after freezing the slot. A
		# participant-loss abort is the shared termination signal: a survivor
		# that still holds the operation open tells every committed survivor
		# to end the match with it (#425 review).
		if barrier == null or barrier.state != COMMITTED:
			return
		var loss_abort: bool = phase == Phase.ABORT and int(event.get("reason", 0)) == Abort.PARTICIPANT_LOST
		if loss_abort:
			_receive_abort(host, index, key, barrier, event)
			return
		if phase != Phase.COMMIT and not (phase == Phase.REPORT and int(event.get("stage", 0)) == Stage.COMMITTED):
			return
	match phase:
		Phase.PREPARE:
			_receive_prepare(host, index, key, barrier, event)
		Phase.REPORT:
			_receive_report(host, index, key, barrier, event)
		Phase.BACKFILL:
			if int(event.get("stage", 0)) == Stage.HISTORY:
				if barrier != null and barrier.state == PENDING:
					var installed: int = Transfer.receive(host, barrier, index, event)
					if installed != Types.Code.OK:
						_abort(host, barrier, Abort.CONFLICTING_HISTORY if installed in [Types.Code.INPUT_ALREADY_SUBMITTED, Types.Code.PROTOCOL_FAILED] else Abort.MISSING_HISTORY)
			else:
				_receive_backfill(host, key, barrier, event)
		Phase.COMMIT:
			_receive_commit(host, peer_index, key, barrier, event)
		Phase.ABORT:
			_receive_abort(host, index, key, barrier, event)


## The proposer collects the survivor windows, certifies the value and commits.
func _drive_proposer(host: Variant, barrier: Barrier, now_us: int) -> void:
	var live: int = _live_survivors(host)
	if _answered(barrier) < live:
		# The other survivors have not answered yet; the prepare is retried.
		_retry(host, barrier, now_us, Phase.PREPARE)
		return
	var cut: int = maxi(barrier.upper, Inventory.highest(barrier.receipts))
	var bound: int = barrier.lower
	for identity: String in barrier.answers:
		if is_gone(identity):
			# A survivor that left after its answer does not hold the agreement back.
			continue
		cut = maxi(cut, maxi(int(barrier.answers[identity]["cut"]), Inventory.highest(barrier.answers[identity]["receipts"])))
		bound = maxi(bound, int(barrier.answers[identity]["bound"]))
	if cut < bound:
		# No frame is retained by every survivor, so they cannot freeze the same value.
		_fail(host, barrier, "no_common_window")
		return
	var selected: int = Transfer.select(self, host, barrier, cut)
	if selected != Types.Code.OK:
		_abort(host, barrier, Abort.MISSING_HISTORY if selected == Types.Code.HISTORY_UNAVAILABLE else Abort.RESOURCE_LIMIT)
		return
	if not Inventory.covers(Inventory.capture(host._core, barrier.slots), barrier.slots, barrier.lower, cut):
		return
	if barrier.digest == 0:
		var value: PackedByteArray = _frozen_value(host, barrier, cut)
		if value.is_empty():
			# This survivor cannot read the value it would freeze.
			_fail(host, barrier, "missing_history")
			return
		barrier.value = value
		barrier.digest = _digest(value)
		barrier.cut = cut
	if barrier.history.first < 0:
		_retry(host, barrier, now_us, Phase.PREPARE)
	var certified: int = 0
	for identity: String in barrier.certificates:
		if is_gone(identity):
			continue
		var certificate: Dictionary = barrier.certificates[identity]
		if int(certificate["cut"]) != barrier.cut or int(certificate["digest"]) != barrier.digest:
			# Two survivors certified different values, so they cannot freeze one value.
			_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		certified += 1
	if certified < live:
		# The all-survivor certificate is not complete yet.
		return
	if barrier.automatic and not _witness_present(barrier):
		# An automatic timeout departure commits only when a fellow survivor
		# attests its own endpoint latched the target's departure. Without that
		# witness a connected or fabricated certificate must not freeze the
		# slot (wallstop/fortress-rollback#385).
		_fail(host, barrier, "missing_witness")
		return
	if not _can_freeze(host, barrier.index, barrier.cut):
		_abort(host, barrier, Abort.MISSING_HISTORY)
		return
	barrier.state = COMMITTED
	barrier.committed_at = host._now
	_close_operation(barrier)
	_send(host, barrier, Phase.COMMIT)
	_freeze(host, barrier.index, barrier.cut, barrier.value, true)


## The follower answers the proposer and certifies the agreed frame and value.
func _drive_follower(host: Variant, barrier: Barrier, now_us: int) -> void:
	if not barrier.adopted:
		# The proposer has not reached this survivor yet.
		return
	if barrier.digest == 0:
		# The first prepare only proposes the frame; the answer carries the window.
		_retry(host, barrier, now_us, Phase.REPORT)
		return
	if barrier.certified:
		# The certificate is retried until the proposer commits it.
		if publication_due(host, barrier, Phase.REPORT, Stage.READY):
			_send(host, barrier, Phase.REPORT, Stage.READY, 0, true)
		return
	if not Inventory.covers(Inventory.capture(host._core, barrier.slots), barrier.slots, barrier.lower, barrier.cut):
		# A final candidate can overtake the donor plan; incomplete history never certifies.
		return
	var retained_value: PackedByteArray = _frozen_value(host, barrier, barrier.cut)
	if not retained_value.is_empty():
		if not barrier.value.is_empty() and barrier.value != retained_value:
			_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		barrier.value = retained_value
	if barrier.value.is_empty():
		# The row was released, so the proposer sends the certified value.
		_send(host, barrier, Phase.REPORT, Stage.NEEDS_VALUE)
		return
	var digest: int = _digest(barrier.value)
	if digest != barrier.digest:
		# This survivor holds a different value for the departed slot.
		_abort(host, barrier, Abort.CONFLICTING_HISTORY)
		return
	barrier.digest = digest
	barrier.ready_receipts = Inventory.capture(host._core, barrier.slots)
	barrier.certified = true
	_send(host, barrier, Phase.REPORT, Stage.READY, 0, true)


## Count one refused prepare and keep the cut/digest it named, so a witness can
## bind its delivery receipt to the exact proposal it published.
func _refuse_prepare(barrier: Barrier, event: Dictionary, reason: String) -> void:
	barrier.refused_proposals += 1
	barrier.refused_cut = int(event.get("cut", -1))
	barrier.refused_digest = int(event.get("cut_digest", 0))
	barrier.refused_reason = reason


## The proposer opened the operation and named the frame it proposes.
func _receive_prepare(host: Variant, index: int, key: String, barrier: Barrier, event: Dictionary) -> void:
	if barrier == null:
		# This survivor has not observed the departure yet; it adopts the operation
		# and answers once it observes the departure itself. The sender is kept, so
		# the replayed prepare is still checked against the coordinator.
		if _prepares.size() >= 8:
			_prepares.clear()
		_prepares[key] = { "event": event.duplicate(true), "sender": index }
		return
	if not _owns_lowest(host, index, barrier.index):
		# Only the survivor that owns the lowest surviving slot may propose.
		_refuse_prepare(barrier, event, "coordinator")
		return
	if not _matches_identity(barrier, event):
		_refuse_prepare(barrier, event, "identity")
		return
	if int(event.get("participants_digest", 0)) != live_roster_digest(host):
		# A proposal whose survivor roster this session cannot reproduce never
		# joins the agreement: the carried roster is validated against the local
		# derivation, never trusted as the anchor. The buffered-prepare path is
		# validated here too, because its roster is read after this survivor
		# observed the departure itself.
		_refuse_prepare(barrier, event, "roster")
		return
	if int(event.get("stage", 0)) == Stage.HISTORY:
		if not Transfer.adopt(host, barrier, event):
			_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		barrier.adopted = true
	var digest: int = int(event.get("cut_digest", 0))
	if barrier.certified:
		# A certified survivor keeps the frame and the value it certified.
		return
	if digest != 0:
		var cut: int = int(event.get("cut", barrier.cut))
		if cut < barrier.upper or cut < barrier.lower or cut < host._core.confirmed_freeze_floor() or cut < Inventory.highest(barrier.receipts):
			_abort(host, barrier, Abort.MISSING_HISTORY)
			return
		barrier.cut = cut
		barrier.digest = digest
	barrier.adopted = true


## A survivor reported its window, its certificate or its need for the value.
func _receive_report(host: Variant, index: int, _key: String, barrier: Barrier, event: Dictionary) -> void:
	if barrier == null:
		return
	if int(event.get("operation", -1)) != barrier.operation:
		# A stale operation never joins the agreement.
		return
	var identity: String = host._ids[index].hex_encode()
	if not barrier.participants.has(identity) \
			or int(event.get("participants_digest", 0)) != barrier.roster_digest:
		# Only a certified participant of the frozen roster may report, and its
		# carried roster must be the one this proposer reproduced.
		return
	var stage: int = int(event.get("stage", Stage.NONE))
	if stage == Stage.COMMITTED:
		# Every committed survivor hears every other survivor's confirmation,
		# so a follower can tell whether the fixed participant set closed the
		# operation everywhere (#425).
		var cut: int = int(event.get("cut", -1))
		var digest: int = int(event.get("cut_digest", 0))
		if cut == barrier.cut and digest == barrier.digest:
			var duplicate: bool = barrier.acknowledged.has(identity) or barrier.commit_acks.has(identity)
			if barrier.state == COMMITTED:
				barrier.acknowledged[identity] = true
			elif barrier.state == PENDING and barrier.role == Role.FOLLOWER and barrier.certified and barrier.digest != 0:
				# Two certified followers can commit the same COMMIT in either
				# delivery order, so a follower retains a peer's earlier
				# confirmation. A pre-digest report cannot seed this state, and
				# the proposer cannot accept an early ACK before its own COMMIT.
				barrier.commit_acks[identity] = true
			var replies: int = int(barrier.confirmation_replies.get(identity, 0))
			if duplicate and replies < 3 and barrier.state == COMMITTED and barrier.role == Role.FOLLOWER and _commit_confirmed(host, barrier):
				# A confirmed follower answers a peer's repeated confirmation
				# with its own, so a follower that missed it can still close.
				barrier.confirmation_replies[identity] = replies + 1
				_send(host, barrier, Phase.REPORT, Stage.COMMITTED, 0, true)
		return
	if barrier.role != Role.PROPOSER:
		return
	if stage == Stage.INVENTORY:
		var reported_cut: int = int(event.get("cut", -1))
		var reported_bound: int = int(event.get("bound", -1))
		var receipts: Dictionary = Inventory.decode(event.get("bytes", PackedByteArray()), barrier.slots, host._config.queue_capacity)
		if reported_cut < 0 or reported_bound < 0 or receipts.is_empty() or int(event.get("chunk_count", 0)) < 1:
			_abort(host, barrier, Abort.MISSING_HISTORY)
			return
		var answer: Dictionary = {
			"cut": reported_cut,
			"bound": reported_bound,
			"available_through": int(event.get("available_through", -1)),
			"chunk_budget": int(event.get("chunk_count", 0)) * 16,
			"receipts": receipts,
			"witnessed": int(event.get("witnessed", 0)) == 1,
		}
		if barrier.answers.has(identity) and barrier.answers[identity] != answer:
			_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		barrier.answers[identity] = answer
		return
	if stage == Stage.NEEDS_VALUE:
		if barrier.digest != 0 and not barrier.value.is_empty():
			# The survivor released the row, so it receives the certified value.
			_send_backfill(host, barrier, identity)
		return
	if stage == Stage.READY:
		if not barrier.answers.has(identity):
			return
		var answer: Dictionary = barrier.answers[identity]
		var receipts: Dictionary = Inventory.decode(event.get("bytes", PackedByteArray()), barrier.slots, host._config.queue_capacity)
		var conflicting: bool = receipts != answer.receipts
		if conflicting and barrier.history.first >= 0:
			conflicting = receipts.size() != answer.receipts.size()
			for slot: int in barrier.slots:
				if answer.receipts[slot].x >= 0 and (not receipts.has(slot) or receipts[slot].x != answer.receipts[slot].x or receipts[slot].y < answer.receipts[slot].y):
					conflicting = true
		if conflicting or int(event.get("bound", -1)) != int(answer.bound):
			_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		if not Inventory.covers(receipts, barrier.slots, int(answer.bound), barrier.cut):
			_abort(host, barrier, Abort.MISSING_HISTORY)
			return
		# The certification-time attestation must match the one this survivor
		# reported with its own window: both derive from its endpoint state for
		# the target, so a mismatch means a corrupted or fabricated report.
		var witnessed: bool = int(event.get("witnessed", 0)) == 1
		if witnessed != bool(answer.witnessed):
			_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		var certificate: Dictionary = { "cut": int(event.get("cut", -1)), "digest": int(event.get("cut_digest", 0)), "witnessed": witnessed }
		if barrier.certificates.has(identity):
			if barrier.certificates[identity] != certificate:
				_abort(host, barrier, Abort.CONFLICTING_HISTORY)
			return
		barrier.certificates[identity] = certificate
		return


## The frozen value arrived in a bounded chunk.
func _receive_backfill(host: Variant, _key: String, barrier: Barrier, event: Dictionary) -> void:
	if barrier == null or barrier.certified:
		# A certified survivor keeps the value it certified.
		return
	if int(event.get("operation", -1)) != barrier.operation:
		return
	var index: int = int(event.get("chunk_index", -1))
	var count: int = int(event.get("chunk_count", 0))
	var bytes: PackedByteArray = event.get("bytes", PackedByteArray())
	if index < 0 or count < 1 or count > MAX_CHUNKS or index >= count or bytes.size() > CHUNK_BYTES:
		return
	barrier.chunk_count = count
	barrier.chunks[index] = bytes
	if barrier.chunks.size() < count:
		return
	var value: PackedByteArray = PackedByteArray()
	for chunk: int in count:
		if not barrier.chunks.has(chunk):
			return
		value.append_array(barrier.chunks[chunk])
	if barrier.digest != 0 and _digest(value) != barrier.digest:
		# The certified value does not match the value the proposer sent.
		_abort(host, barrier, Abort.CONFLICTING_HISTORY)
		return
	barrier.value = value


## The commit is irreversible, but only after this survivor certified the value.
func _receive_commit(host: Variant, index: int, _key: String, barrier: Barrier, event: Dictionary) -> void:
	if barrier == null:
		return
	if int(event.get("operation", -1)) != barrier.operation:
		return
	var cut: int = int(event.get("cut", -1))
	var digest: int = int(event.get("cut_digest", 0))
	if cut != barrier.cut or digest != barrier.digest:
		return
	if barrier.state == COMMITTED:
		# The acknowledgement is repeated, so a lost one does not stall the proposer.
		_send(host, barrier, Phase.REPORT, Stage.COMMITTED)
		return
	if barrier.state != PENDING:
		return
	if not barrier.certified:
		# A commit without the local certificate is refused.
		return
	if not _can_freeze(host, index, cut):
		_abort(host, barrier, Abort.MISSING_HISTORY)
		return
	barrier.state = COMMITTED
	barrier.committed_at = host._now
	_close_operation(barrier)
	_freeze(host, index, cut, barrier.value, true)
	if not _send(host, barrier, Phase.REPORT, Stage.COMMITTED):
		barrier.confirmation_failed = true


## Another survivor closed the operation without committing.
func _receive_abort(host: Variant, index: int, _key: String, barrier: Barrier, event: Dictionary) -> void:
	if barrier == null:
		return
	if int(event.get("operation", -1)) != barrier.operation:
		return
	var reason: int = int(event.get("reason", Abort.TIMEOUT))
	if barrier.state == COMMITTED:
		# A committed survivor accepts the shared participant-loss signal even
		# when its own local acknowledgements look complete. The sender is not
		# closed, so continuing would let one survivor run while the other ends
		# the same operation (#425 review).
		if reason == Abort.PARTICIPANT_LOST:
			var identity: String = host._ids[index].hex_encode()
			if barrier.broken:
				# This survivor already published its own loss and is retrying
				# the signal. One reply must not stop recovery for the other
				# required survivors, so it ends only when every live
				# participant replied (#425 review).
				barrier.abort_acks[identity] = true
				if _abort_acknowledged(host, barrier):
					barrier.broken = false
					barrier.state = FAILED
					host._core.terminate(Types.Code.PROTOCOL_FAILED)
			else:
				# Acknowledge the shared termination signal, then end. The
				# sender records this survivor's reply.
				_send(host, barrier, Phase.ABORT, Stage.NONE, Abort.PARTICIPANT_LOST, false)
				_fail(host, barrier, _abort_reason(reason), false)
		return
	if barrier.state != PENDING:
		return
	_fail(host, barrier, _abort_reason(reason), false)


## True when every live participant of the broken operation acknowledged the
## shared participant-loss abort.
func _abort_acknowledged(_host: Variant, barrier: Barrier) -> bool:
	for identity: String in barrier.participants:
		if is_gone(identity):
			continue
		if not barrier.abort_acks.has(identity):
			return false
	return true


## This tier derives one operation locally from the target's frozen roster and eras.
func _matches_identity(barrier: Barrier, event: Dictionary) -> bool:
	return (
		int(event.get("operation", -1)) == barrier.operation and int(event.get("coordinator", -1)) == barrier.coordinator
		and int(event.get("coordinator_generation", -1)) == barrier.coordinator_generation
		and int(event.get("target_set_digest", -1)) == barrier.target_set_digest and event.get("slots", PackedByteArray()) == _targets(barrier)
	)


## This tier derives one operation locally from the target's frozen eras. The
## pinned source derives the same generation-local sequence (the highest target
## era plus one), so the derivations compose; its field documentation names a
## coordinator-local monotonic counter while its reviewed derivation is this
## one, and the closed-operation journal below carries the pinned refusal of
## replayed or stale operations.
func _sequence(generations: PackedInt32Array) -> int:
	var highest: int = 0
	for era: int in generations:
		highest = maxi(highest, era)
	return highest + 1


## The journal identity of one barrier message.
func _closed_key(event: Dictionary) -> String:
	return "%d:%d:%d:%d" % [
		int(event.get("coordinator", -1)),
		int(event.get("coordinator_generation", -1)),
		int(event.get("operation", -1)),
		int(event.get("target_set_digest", -1)),
	]


## Remember the full identity of a finished operation. The journal's hard cap
## is the supported roster bound; the overflow policy is evict-oldest, like the
## pinned source's bounded closed-operation deque.
func _close_operation(barrier: Barrier) -> void:
	var key: String = "%d:%d:%d:%d" % [barrier.coordinator, barrier.coordinator_generation, barrier.operation, barrier.target_set_digest]
	if not _closed.has(key):
		_closed.append(key)
	while _closed.size() > CLOSED_JOURNAL_CAP:
		_closed.pop_front()


## A pending certificate keeps its original remote participants until commit.
func _participant_lost(barrier: Barrier) -> bool:
	for identity: String in barrier.participants:
		if is_gone(identity):
			return true
	return false


## A committed survivor detected that its fixed participant set broke. Tell
## every other survivor before ending, so a survivor whose local
## acknowledgements looked complete still ends the same operation (#425).
func _break_commit(host: Variant, barrier: Barrier) -> void:
	if barrier.broken:
		return
	barrier.broken = true
	barrier.broken_at = host._now
	_send(host, barrier, Phase.ABORT, Stage.NONE, Abort.PARTICIPANT_LOST)
	host._publish_event({ "kind": "peer_drop_unconfirmed", "peer": host._ids[barrier.index].duplicate(), "reason": "participant_lost" })


## Every committed operation that this departing member leaves open. The same
## survivor can hold more than one committed barrier, so all of them are
## returned and broken rather than only the first match (#425 review).
func _broken_commits(host: Variant, identity: String) -> Array[Barrier]:
	var result: Array[Barrier] = []
	for key: String in _barriers.keys():
		var barrier: Barrier = _barriers[key]
		if barrier.broken or barrier.state != COMMITTED or not barrier.participants.has(identity):
			continue
		if identity == _coordinator_identity(host, barrier):
			# The coordinator's own commit is the COMMIT every survivor
			# received, so it never sends a separate confirmation.
			continue
		if barrier.acknowledged.has(identity) or barrier.commit_acks.has(identity):
			# The departing member confirmed the commit. Its own departure is a
			# serial second drop, not a missing participant of this operation.
			continue
		result.append(barrier)
	return result


## True when every participant except the proposer confirmed the commit. The
## proposer's own commit is the COMMIT every committed survivor received, so it
## needs no separate acknowledgement; the remaining participants must each
## prove they applied the same irreversible decision.
func _commit_confirmed(host: Variant, barrier: Barrier) -> bool:
	var coordinator: String = _coordinator_identity(host, barrier)
	for identity: String in barrier.participants:
		if identity == coordinator:
			continue
		if not barrier.acknowledged.has(identity) and not barrier.commit_acks.has(identity):
			return false
	return true


## The identity of the survivor that owns the barrier's coordinator slot.
func _coordinator_identity(host: Variant, barrier: Barrier) -> String:
	for index: int in range(host._ids.size()):
		if host._slots_by_peer[index].has(barrier.coordinator):
			return host._ids[index].hex_encode()
	return ""


## The number of survivors that answered and still take part in the match.
func _answered(barrier: Barrier) -> int:
	var count: int = 0
	for identity: String in barrier.answers:
		if not is_gone(identity):
			count += 1
	return count


## The frozen value of the departed slots at the agreed frame.
func _frozen_value(host: Variant, barrier: Barrier, cut: int) -> PackedByteArray:
	if cut < 0:
		return PackedByteArray()
	var value: PackedByteArray = PackedByteArray()
	for slot: int in barrier.slots:
		var bytes: PackedByteArray = host._core.retained_input(slot, cut)
		if bytes.is_empty():
			# The row was released, so this survivor needs the certified value.
			return PackedByteArray()
		value.append_array(bytes)
	return value


## Freeze the departed peer's slots at the agreed frame and publish the agreed value.
func _freeze(host: Variant, index: int, cut: int, value: PackedByteArray, certified: bool) -> bool:
	var key: String = host._ids[index].hex_encode()
	if not _can_freeze(host, index, cut):
		host._publish_event({ "kind": "peer_drop_unconfirmed", "peer": host._ids[index].duplicate(), "reason": "missing_history" })
		host._core.terminate(Types.Code.PROTOCOL_FAILED)
		return false
	var offset: int = 0
	var width: int = host._config.input_width
	for slot: int in host._slots_by_peer[index]:
		var bytes: PackedByteArray = PackedByteArray()
		if value.size() >= (offset + 1) * width:
			bytes = value.slice(offset * width, (offset + 1) * width)
		offset += 1
		var code: int = Types.Code.OK
		if certified and not bytes.is_empty():
			# The certified value is installed, so the survivors freeze the same bytes.
			code = host._core.freeze_player_with_value(slot, cut, bytes)
		else:
			code = host._core.freeze_player(slot, cut)
		if code != Types.Code.OK:
			# Without an agreed value the survivors would freeze on different bytes.
			host._publish_event({ "kind": "peer_drop_unconfirmed", "peer": host._ids[index].duplicate(), "reason": "missing_history" })
			host._core.terminate(Types.Code.PROTOCOL_FAILED)
			return false
	_dropped[key] = { "frame": cut, "slots": host._slots_by_peer[index].duplicate() }
	# The departed peer never reports another checksum and must not hold the window back.
	host._checksums.abandon(host._ids[index])
	host._publish_event({ "kind": "peer_dropped", "peer": host._ids[index].duplicate(), "frame": cut })
	return true


func _can_freeze(host: Variant, index: int, cut: int) -> bool:
	for slot: int in host._slots_by_peer[index]:
		if host._core.validate_player_freeze(slot, cut) != Types.Code.OK:
			return false
	return true


## An incomplete agreement cannot authorize a freeze, even after a candidate was published.
func _fail(host: Variant, barrier: Barrier, reason: String, notify: bool = true) -> void:
	barrier.state = FAILED
	_close_operation(barrier)
	host._publish_event({ "kind": "peer_drop_unconfirmed", "peer": host._ids[barrier.index].duplicate(), "reason": reason })
	if notify:
		# The other survivors stop waiting instead of timing out on their own.
		var abort: int = Abort.MISSING_WITNESS if reason == "missing_witness" else Abort.MISSING_HISTORY if reason in ["missing_history", "no_common_window"] else Abort.TIMEOUT
		_send(host, barrier, Phase.ABORT, Stage.NONE, abort)
	host._core.terminate(Types.Code.PROTOCOL_FAILED)


## A conflicting history closes the operation and ends the match.
func _abort(host: Variant, barrier: Barrier, reason: int) -> void:
	if barrier.state != PENDING:
		return
	barrier.state = FAILED
	_close_operation(barrier)
	_send(host, barrier, Phase.ABORT, Stage.NONE, reason)
	host._publish_event({ "kind": "peer_drop_unconfirmed", "peer": host._ids[barrier.index].duplicate(), "reason": _abort_reason(reason) })
	host._core.terminate(Types.Code.PROTOCOL_FAILED)


## The published reason of an aborted operation.
func _abort_reason(reason: int) -> String:
	match reason:
		Abort.SUPERSEDED:
			return "superseded"
		Abort.MISSING_HISTORY:
			return "missing_history"
		Abort.CONFLICTING_HISTORY:
			return "conflicting_history"
		Abort.PARTICIPANT_LOST:
			return "participant_lost"
		Abort.GENERATION_CHANGED:
			return "generation_changed"
		Abort.RESOURCE_LIMIT:
			return "resource_limit"
		Abort.MISSING_WITNESS:
			return "missing_witness"
	return "timeout"


## Each accepted destination owns its retry deadline, including partial sends.
func publication_due(host: Variant, barrier: Barrier, phase: int, stage: int) -> bool:
	var digest: int = int(_payload(barrier, phase, stage, 0).cut_digest)
	for index: int in host._ids.size():
		if index == barrier.index or is_gone(host._ids[index].hex_encode()):
			continue
		var previous: Dictionary = barrier.sent_to.get(index, { })
		if (
			previous.is_empty() or previous.phase != phase or previous.stage != stage \
					or previous.digest != digest
			or host._now - int(previous.at) >= RETRY_US
		):
			return true
	return false


## The one publication seam of every barrier payload, the donor plan included.
## The observer fixture hooks here, so a published control can be paired with
## its routing no matter which production path sent it.
func _publish(host: Variant, index: int, payload: Dictionary) -> int:
	return host._endpoint(index).send_drop_barrier(payload, host._now)


## Send one barrier phase to every survivor that still takes part in the match.
func _send(host: Variant, barrier: Barrier, phase: int, stage: int = Stage.NONE, reason: int = 0, retry: bool = false) -> bool:
	if phase == Phase.REPORT:
		# Every report re-derives its attestation from this survivor's own
		# endpoint for the target, so a stored flag cannot outlive the state.
		barrier.witnessed = _witnessed(host, barrier.index)
	_sweep_journal(host, barrier)
	var payload: Dictionary = _payload(barrier, phase, stage, reason)
	var sent: bool = true
	for index: int in range(host._ids.size()):
		if index == barrier.index:
			continue
		var key: String = host._ids[index].hex_encode()
		if is_gone(key):
			continue
		if phase == Phase.COMMIT and barrier.acknowledged.has(key):
			continue
		if phase == Phase.ABORT and barrier.abort_acks.has(key):
			continue
		var previous: Dictionary = barrier.sent_to.get(index, { })
		if (
			retry and not previous.is_empty() and previous.phase == phase and previous.stage == stage \
					and previous.digest == payload.cut_digest
			and host._now - int(previous.at) < RETRY_US
		):
			continue
		var code: int = _publish(host, index, payload)
		if code != I.Code.OK:
			# A refused barrier message never reaches the survivor.
			sent = false
		else:
			barrier.sent_to[index] = { "phase": phase, "stage": stage, "digest": payload.cut_digest, "at": host._now }
			if phase == Phase.REPORT and stage == Stage.READY:
				# An accepted certificate yields to donor data despite another refused link.
				barrier.history.plan_turn = false
	return sent


## The retransmission journal keeps at most one entry per live member. The
## hard cap is the fixed membership; the overflow policy is eviction of a
## departed member's entry, because a departed destination can never be
## retried again and its record must not outlive it.
func _sweep_journal(host: Variant, barrier: Barrier) -> void:
	for index: int in barrier.sent_to.keys():
		if is_gone(host._ids[index].hex_encode()):
			barrier.sent_to.erase(index)


## The wire payload of one barrier phase.
func _payload(barrier: Barrier, phase: int, stage: int, reason: int) -> Dictionary:
	var cut: int = barrier.cut
	var bound: int = barrier.lower
	var digest: int = 0
	var witnessed: int = 0
	if phase == Phase.REPORT and stage in [Stage.INVENTORY, Stage.READY]:
		# A survivor's window report and its certificate attest its own
		# endpoint state for the target; no other phase consumes the field.
		witnessed = 1 if barrier.witnessed else 0
	if phase == Phase.REPORT and stage == Stage.INVENTORY:
		# The inventory report carries this survivor's own window.
		cut = barrier.upper
	elif phase == Phase.PREPARE or phase == Phase.COMMIT or stage == Stage.READY or stage == Stage.COMMITTED:
		# A prepare that carries a digest is the final candidate; the commit names
		# the certified frame and value.
		digest = barrier.digest
	return {
		"phase": phase,
		"stage": stage,
		"reason": reason,
		"coordinator": barrier.coordinator,
		"coordinator_generation": barrier.coordinator_generation,
		"operation": barrier.operation,
		"target_set_digest": barrier.target_set_digest,
		"participants_digest": barrier.roster_digest,
		"cut": cut,
		"bound": bound,
		"available_through": barrier.available_through,
		"cut_digest": digest,
		"witnessed": witnessed,
		"chunk_index": 0,
		"chunk_count": barrier.chunk_budget / 16 if phase == Phase.REPORT and stage == Stage.INVENTORY else barrier.chunk_count,
		"data": _targets(barrier),
		"bytes": (
			Inventory.encode(barrier.ready_receipts if stage == Stage.READY else barrier.receipts, barrier.slots)
			if phase == Phase.REPORT and stage in [Stage.INVENTORY, Stage.READY]
			else PackedByteArray()
		),
	}


## The wire payload of the frozen value's backfill chunks.
func _send_backfill(host: Variant, barrier: Barrier, identity: String) -> void:
	if barrier.value.is_empty():
		return
	var count: int = maxi(1, (barrier.value.size() + CHUNK_BYTES - 1) / CHUNK_BYTES)
	barrier.chunk_count = count
	for peer: int in range(host._ids.size()):
		if host._ids[peer].hex_encode() != identity:
			continue
		for chunk: int in count:
			var payload: Dictionary = _payload(barrier, Phase.BACKFILL, Stage.NONE, 0)
			payload["chunk_index"] = chunk
			payload["chunk_count"] = count
			payload["bytes"] = barrier.value.slice(chunk * CHUNK_BYTES, mini((chunk + 1) * CHUNK_BYTES, barrier.value.size()))
			_publish(host, peer, payload)
		return


## The target list of a barrier: the departed peer's slots and their eras.
func _targets(barrier: Barrier) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	for index: int in barrier.slots.size():
		result.append(barrier.slots[index])
		result.append(barrier.generations[index] & 255)
		result.append((barrier.generations[index] >> 8) & 255)
	return result


## The eras of a departed peer's slots.
func _generations(host: Variant, index: int) -> PackedInt32Array:
	var era: int = host._era(index)
	var result: PackedInt32Array = PackedInt32Array()
	for slot: int in host._slots_by_peer[index]:
		result.append(era)
	return result


## The slots named by a received target list.
func _read_slots(data: PackedByteArray) -> PackedInt32Array:
	var result: PackedInt32Array = PackedInt32Array()
	var index: int = 0
	while index + 2 < data.size():
		result.append(data[index])
		index += 3
	return result


## The digest of the departed slots' target set.
func _target_digest(slots: PackedInt32Array, generations: PackedInt32Array) -> int:
	var bytes: PackedByteArray = PackedByteArray()
	for index: int in slots.size():
		bytes.append(slots[index])
		bytes.append(generations[index] & 255)
		bytes.append((generations[index] >> 8) & 255)
	return _digest(bytes)


## The digest of one survivor roster, in roster order. Every survivor derives
## the same fixed-membership roster, so equal rosters digest equal bytes; the
## digest is a consistency check, not an integrity primitive. The concatena-
## tion is unambiguous because validated roster identities are exactly eight
## bytes wide.
func _roster_digest(participants: PackedStringArray) -> int:
	var bytes: PackedByteArray = PackedByteArray()
	for identity: String in participants:
		bytes.append_array(identity.to_ascii_buffer())
	return _digest(bytes)


## The roster this session can currently reproduce: every member that has not
## left the match, in roster order. A proposal whose carried roster digest
## differs from this derivation never joins the agreement.
func live_roster_digest(host: Variant) -> int:
	return _roster_digest(live_roster(host))


## The live roster itself, for diagnostics and validation.
func live_roster(host: Variant) -> PackedStringArray:
	var participants: PackedStringArray = PackedStringArray()
	for identity: PackedByteArray in host._roster:
		if not is_gone(identity.hex_encode()):
			participants.append(identity.hex_encode())
	return participants


## The deterministic digest of the frozen value. It is a consistency check, not
## an integrity primitive: the value is agreed by the survivors, not authenticated.
func _digest(bytes: PackedByteArray) -> int:
	var value: int = FNV_OFFSET
	for byte: int in bytes:
		value = ((value ^ byte) * FNV_PRIME) & DIGEST_MASK
	if value == 0:
		value = 1
	return value


## Retry a barrier phase on the bounded interval.
func _retry(host: Variant, barrier: Barrier, _now_us: int, phase: int) -> void:
	_send(host, barrier, phase, Stage.INVENTORY if phase == Phase.REPORT else Stage.NONE, 0, true)


## The frame through which this survivor retains the departed slot's inputs.
func _available_through(host: Variant, barrier: Barrier) -> int:
	var frames: PackedInt64Array = host._core.received_frames()
	var through: int = 2147483647
	for slot: int in barrier.slots:
		if slot >= frames.size():
			return -1
		through = mini(through, frames[slot])
	return through


## True when every survivor that still takes part in the match acknowledged the commit.
func _acknowledged_by_all(host: Variant, barrier: Barrier) -> bool:
	return _commit_confirmed(host, barrier)


## The peers that still take part in the match besides this survivor.
func _live_survivors(host: Variant) -> int:
	var count: int = 0
	for index: int in range(host._ids.size()):
		if not is_gone(host._ids[index].hex_encode()):
			count += 1
	return count


## True when at least one surviving follower certified a witnessed attestation.
func _witness_present(barrier: Barrier) -> bool:
	for identity: String in barrier.certificates:
		if is_gone(identity):
			continue
		if barrier.certificates[identity].get("witnessed", false):
			return true
	return false


## Whether this survivor's own endpoint for the departed peer latched a
## departure: the silence flag or a terminated endpoint. This session cannot
## read another member's verdict, so the verdict travels as an attested barrier
## report instead of being assumed.
func _witnessed(host: Variant, index: int) -> bool:
	var status: Dictionary = host._endpoint(index).status()
	return status.get("interrupted") == true or status.get("state") != "running"


## An automatic timeout departure may only open the certificate while a strict
## majority of the membership epoch remains locally reachable, counting this
## session and every not-yet-dropped peer whose endpoint is still running
## without a latched interruption. The departed member counts toward the epoch
## until its own certificate commits, so an even split refuses on both sides
## instead of staging complementary freezes (wallstop/fortress-rollback#385).
## Goodbye departures keep the explicit path, and the certificate additionally
## requires one attested witness: a follower whose own endpoint for the target
## latched the departure (wallstop/fortress-rollback#385, #353).
func _automatic_quorum(host: Variant, index: int) -> Dictionary:
	var reachable: int = 1
	var membership: int = 2
	for peer: int in range(host._ids.size()):
		if peer == index or is_gone(host._ids[peer].hex_encode()):
			continue
		membership += 1
		var status: Dictionary = host._endpoint(peer).status()
		if status.get("state") == "running" and status.get("interrupted") != true:
			reachable += 1
	return { "met": reachable * 2 > membership, "reachable": reachable, "membership": membership }


## The lowest surviving slot decides which survivor proposes the coordinated drop.
## A peer that already left does not own a surviving slot, so it never proposes.
func _lowest_slot(host: Variant, dropped: int) -> int:
	var lowest: int = 2147483647
	for slot: int in host._config.local_players:
		lowest = mini(lowest, slot)
	for index: int in range(host._ids.size()):
		if index == dropped or is_gone(host._ids[index].hex_encode()):
			continue
		for slot: int in host._slots_by_peer[index]:
			lowest = mini(lowest, slot)
	return lowest


## The survivor that owns the lowest surviving slot proposes the drop.
func _proposes(host: Variant, dropped: int) -> bool:
	return host._config.local_players.has(_lowest_slot(host, dropped))


## The sender of a proposal owns the lowest surviving slot.
func _owns_lowest(host: Variant, sender: int, dropped: int) -> bool:
	return host._slots_by_peer[sender].has(_lowest_slot(host, dropped))


## The connected era of one slot: the peer that owns it.
func _era_of_slot(host: Variant, slot: int) -> int:
	if host._config.local_players.has(slot):
		return host._era(-1)
	for index: int in range(host._ids.size()):
		if host._slots_by_peer[index].has(slot):
			return host._era(index)
	return 0


## The departed peer's slots, matched against the roster.
func _peer_for(host: Variant, data: PackedByteArray) -> int:
	var slots: PackedInt32Array = _read_slots(data)
	if slots.is_empty():
		return -1
	for index: int in range(host._ids.size()):
		var owned: PackedInt32Array = host._slots_by_peer[index]
		if owned.size() != slots.size():
			continue
		var same: bool = true
		for position: int in range(owned.size()):
			if owned[position] != slots[position]:
				same = false
				break
		if same:
			return index
	return -1
