extends SceneTree

const Fallback = preload("res://addons/fortress_rollback/transport/signalfish_fallback.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Protocol = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const PACKETS: int = 128
const TURNS: int = 256
const EXPECTED_SHA256: Dictionary = {
	2: "1cf81ed555ba2620a42b553c1a1f5cdde505a625fdd2eb43042500fc2ed63f6f",
	4: "beae96b71d81576f97aa9b50c5557325fda9a34cc9a0493d4f3dec5658e432fc",
	8: "f949ed5471a4e6294135dcc724feb04839687289dd66577c3e6bd7382670fa5f",
}


func _initialize() -> void:
	for count: int in [2, 4, 8]:
		var roster: PackedStringArray = []
		for index: int in count:
			roster.append("00000000-0000-4000-8000-%012d" % [index + 1])
		var membership: Membership = Membership.new()
		var profile: Protocol.Config = Protocol.Config.new()
		profile.player_count = count
		profile.input_width = 1
		profile.neutral_input = PackedByteArray([0])
		if membership.configure(roster[0], roster, "0123456789abcdef".to_ascii_buffer(), "87654321".to_ascii_buffer(), profile) != OK:
			quit(1)
			return
		var route: Fallback = Fallback.new()
		route._membership = membership
		for index: int in PACKETS:
			route._pending.append(Peer.Packet.new(membership.identity(roster[1 + (index % (count - 1))]), PackedByteArray([index])))
		for _turn: int in 32:
			route._fair_pending()
		var timings: Array[int] = []
		var canonical: PackedByteArray = []
		var digest: String = ""
		for _run: int in 7:
			route._route_cursor = 0
			var elapsed: int = 0
			canonical.clear()
			for _turn: int in TURNS:
				var start: int = Time.get_ticks_usec()
				var order: Array[Peer.Packet] = route._fair_pending()
				elapsed += Time.get_ticks_usec() - start
				for packet: Peer.Packet in order:
					canonical.append(packet.bytes[0])
			var hash: HashingContext = HashingContext.new()
			hash.start(HashingContext.HASH_SHA256)
			hash.update(canonical)
			digest = hash.finish().hex_encode()
			if canonical.size() != PACKETS * TURNS or digest != EXPECTED_SHA256[count]:
				push_error("Fallback packet order changed for %d players." % count)
				quit(1)
				return
			timings.append(elapsed)
		var ranked: Array[int] = timings.duplicate()
		ranked.sort()
		print(
			JSON.stringify(
				{ "peers": count, "packets": PACKETS, "turns": TURNS, "checks": canonical.size(), "median_us": ranked[3], "samples_us": timings, "ordered_sha256": digest }
			)
		)
	quit()
