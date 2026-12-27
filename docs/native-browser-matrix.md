# Native browser release matrix

This inventory records hosted results from the
[native qualification workflow](../.github/workflows/gdextension-experiment.yml).
The historical search for [#670](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/670)
covers six browser profiles on Godot 4.3 and 4.7.2. The
[release criteria](verification-policy.md#first-supported-native-release)
require all applicable results on the same release candidate and its packages.

## Stock Chromium rooms

### Same-candidate Chromium profile

All rows used the fixed candidate checkout
`21dc610930266b236159bfd97725437b77853675` on branch
`qualify/native-candidate-21dc6109`, Chromium 156.0.8078.4, Playwright 1.64.1,
and stock SignalFish `fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default
timing.
[Run 52042370777](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777)
dispatched the profile's full configured room set. Both the Godot 4.3 and 4.7.2
Web jobs and their playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:2` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 42 |
| `mesh-close:4` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 44 |
| `mesh-recovery:4` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 105 |
| `mesh-recovery:4` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 102 |
| `mesh-recovery-overlap:4` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 230 |
| `mesh-recovery-overlap:4` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 229 |
| `relay:2` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:2` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.3 | [17949407771](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949407771) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.7.2 | [17949169038](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042370777/artifacts/17949169038) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |

Both ZIP digests matched GitHub. Both pins produced an addon archive with
SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching `qualification.json`, each room receipt and the current target
qualification Web archive. The packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`) matched
the staged and exported hashes in every receipt. Every receipt lists the ten
configured cells. Every browser instance reports Chromium
156.0.8078.4.

Every archive log hash matched its receipt. The replays matched the original
input rows and equal canonical snapshots across seats. Plain mesh and relay
rooms replayed 40 frames. `mesh-startup:4` replayed 40 frames, `mesh-close:4` 42
and 44, `mesh-recovery:4` 105 and 102, and `mesh-recovery-overlap:4` 230 and 229
on Godot 4.3 and 4.7.2. Each plain mesh room (`mesh:2`, `mesh:4`, `mesh:8`)
started on a complete mesh, carried direct traffic on every channel and listed
no relay peer. Each forced-relay room carried relay traffic, no mesh traffic and
no WebRTC channel. The startup rooms moved the blocked pair to relay on the
first tick after the 3000 ms grace, and the healthy pair stayed direct. The
close rooms opened as a full direct mesh, closed one gameplay channel on peer
index 0, then carried the affected pair on relay. Every seat reported native
expiry for a remote endpoint. The replacement rooms restored the expected pairs.
In both overlap rooms, peer indices 0 and 1 recovered on attempt 2 after the
first Offer was dropped; peer indices 2 and 3 recovered on attempt 1. Each new
channel carried direct input both ways with fresh reciprocal ICE credentials,
and the old channel and connection retired. No room reported a close warning,
and every seat issued a successful Leave.

Use `cell=all` (the default) to record a complete profile; a batch that names
individual cells is partial and does not close #39. Every run in this matrix
used the fixed candidate branch `qualify/native-candidate-21dc6109`; a refresh
pins its own candidate branch and re-dispatches all six profiles.

## Stock Firefox rooms

### Same-candidate Firefox profile

All rows used the fixed candidate checkout
`21dc610930266b236159bfd97725437b77853675` on branch
`qualify/native-candidate-21dc6109`, Firefox 157.0, Playwright 1.64.1, and stock
SignalFish `fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing.
[Run 52042373091](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091)
dispatched the profile's full configured room set. Both the Godot 4.3 and 4.7.2
Web jobs and their playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:2` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-recovery:4` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 93 |
| `mesh-recovery:4` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 103 |
| `mesh-recovery-overlap:4` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 309 |
| `mesh-recovery-overlap:4` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 360 |
| `relay:2` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:2` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.3 | [17949057476](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949057476) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.7.2 | [17949477095](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042373091/artifacts/17949477095) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |

Both ZIP digests matched GitHub. Both pins produced an addon archive with
SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching `qualification.json`, each room receipt and the current target
qualification Web archive. The packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`) matched
the staged and exported hashes in every receipt. Every receipt lists the ten
configured cells. Every browser instance reports Firefox
157.0.

Every archive log hash matched its receipt. The replays matched the original
input rows and equal canonical snapshots across seats. Plain mesh and relay
rooms replayed 40 frames. `mesh-startup:4` replayed 40 frames, `mesh-close:4` 40
and 40, `mesh-recovery:4` 93 and 103, and `mesh-recovery-overlap:4` 309 and 360
on Godot 4.3 and 4.7.2. Each plain mesh room (`mesh:2`, `mesh:4`, `mesh:8`)
started on a complete mesh, carried direct traffic on every channel and listed
no relay peer. Each forced-relay room carried relay traffic, no mesh traffic and
no WebRTC channel. The startup rooms moved the blocked pair to relay on the
first tick after the 3000 ms grace, and the healthy pair stayed direct. The
close rooms opened as a full direct mesh, closed one gameplay channel on peer
index 0, then carried the affected pair on relay. Every seat reported native
expiry for a remote endpoint. The replacement rooms restored the expected pairs.
In both overlap rooms, peer indices 0 and 1 recovered on attempt 2 after the
first Offer was dropped; peer indices 2 and 3 recovered on attempt 1. Each new
channel carried direct input both ways with fresh reciprocal ICE credentials,
and the old channel and connection retired. No room reported a close warning,
and every seat issued a successful Leave.

### Four-seat mesh and two-seat relay

Both dispatches passed at `b169d0dafaa7cd8d44742696a589e374333e720a`
with Firefox 157.0, Playwright 1.64.1 and the pinned stock SignalFish server
`fc75b0e0622a39d5b1536aae5729b969c18d53ce`. The rooms used the default timing
and the single-threaded Web templates pinned for each engine.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:4` | 4.3 | [15904003582](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47453599248/artifacts/15904003582) | `7d9c892ec5d3ff363e8ca5d61ed80944a2286145070974b4f62d20485cfbff68` | 40 |
| `mesh:4` | 4.7.2 | [15903748857](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47453599248/artifacts/15903748857) | `0fe46b83d5be73c899d742a98bd68a95e85f3616592d48bf9b103cb3f51ea792` | 40 |
| `relay:2` | 4.3 | [15903108148](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47453603683/artifacts/15903108148) | `c6bb2e6832730c241ceb814148a8f727512cf024670e966dea20ad1fa186e9b6` | 40 |
| `relay:2` | 4.7.2 | [15902948312](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47453603683/artifacts/15902948312) | `757ba9e3b410c590566ccb597963562d7ecaec9d8c1e11a0d151b67b343ea65c` | 40 |

Each room passed the route, rollback and teardown assertions. The archive
audit verified all four GitHub ZIP digests and replayed the confirmed input
rows and canonical snapshots. The two addon archives per pin have 112
identical member hashes and file attributes. ZIP timestamps differ between
the builds, so each receipt still names its own addon digest.

The [original Godot 4.7.2 relay attempt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47451353634/artifacts/15901884221)
failed in the lobby with `No interface 'fortressPhysical' registered.` Its
receipt reports `passed: false` and zero completed results. The repaired
bridge checks for the optional diagnostic observer before looking it up.

### Two- and eight-seat direct mesh

Both dispatches used `410d1268d70adab03542274074c496f7ed536f1c`, Firefox
157.0, Playwright 1.64.1 and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` with default timing. Each Web job
and its playable room step concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [15911948120](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47471581073/artifacts/15911948120) | `1195ea5dabff1d9b2b290bb62dce6e1b44ef6065291d8f01a43e8f2c379a9d79` | 40 |
| `mesh:2` | 4.7.2 | [15911929606](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47471581073/artifacts/15911929606) | `89a80f29f4aca3a9cddf468e3d90826eacd85be00ca46499929ec99197fab267` | 40 |
| `mesh:8` | 4.3 | [15912810082](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47471583465/artifacts/15912810082) | `8470117cb49e29f927338885aa3f0c95ed103dba7d49aa1457a11cec8a70f544` | 40 |
| `mesh:8` | 4.7.2 | [15912800060](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47471583465/artifacts/15912800060) | `985b9db769e91f4b87fee98f7ff54a17fb943b99b3383b672d061f0572e53c6f` | 40 |

The archive audit verified all four GitHub ZIP digests. The packaged native
Web module hash matched the staged and exported module hashes in each
receipt. Each seat used one or seven direct gameplay channels, according to
room size, with zero relay gameplay packets. Replaying the logs verified
the original input rows and canonical snapshots for all 40 frames per
room. Each seat reported a successful Leave, with zero close errors.

### Four- and eight-seat forced relay

Both dispatches used `54dabb71e8875cdefc4ee66dc5acb1035115e35e`, Firefox
157.0, Playwright 1.64.1, and the stock SignalFish server at
`fc75b0e0622a39d5b1536aae5729b969c18d53ce`. They used default timing on the
single-threaded Web exports. All four playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `relay:4` | 4.3 | [15913428634](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47475645986/artifacts/15913428634) | `993101be0d6506cdae79922fc707b856b27f8f13e99413549f19f00a0156f23c` | 40 |
| `relay:4` | 4.7.2 | [15914237931](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47475645986/artifacts/15914237931) | `5e33a10437ef0f53353b7e3c6bb58fbcfdbc596546e7bb22c8da1712a1486e9c` | 40 |
| `relay:8` | 4.3 | [15914058618](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47475648063/artifacts/15914058618) | `6aadb917fa03b09e97f462f7d3a97deb803a827b98d6e9e882c1478bed3f6d5e` | 40 |
| `relay:8` | 4.7.2 | [15914357115](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47475648063/artifacts/15914357115) | `7a6eaa35aad8aca1dd210a3aa8e8d292cc26b62c003a0b15b1b622a2e674783e` | 40 |

All four GitHub ZIP digests matched. The native Web module in each addon
matched the staged and exported module hashes. Each seat sent and received
original inputs over private relay with every other seat. All rooms reported
zero direct gameplay packets and zero close errors. The archive audit
replayed the confirmed inputs and canonical snapshots for each room.

### Four-seat startup and channel loss

Both dispatches used `ce968519becfd870d785c6d54f19f67953514af0`, Firefox
157.0, Playwright 1.64.1, and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing. All four
playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh-startup:4` | 4.3 | [15914612831](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47478274678/artifacts/15914612831) | `c8e787b42191276192de0966b1eb87c45d191fbc0d5c21ddd2bfa7530e8f012e` | 40 |
| `mesh-startup:4` | 4.7.2 | [15914598028](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47478274678/artifacts/15914598028) | `e15d34c750a63c09d9d289072a188d3d3b4e3fcb918dd577c25c41dba8f36119` | 40 |
| `mesh-close:4` | 4.3 | [15914902335](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47478274724/artifacts/15914902335) | `7da48900a5cacaa7ee7499da7b174ff4200ef4bc22123789fcc42ca6d7314f9d` | 40 |
| `mesh-close:4` | 4.7.2 | [15914662683](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47478274724/artifacts/15914662683) | `c5ad627459eeac23c28cea4523a910049529132b5257c662ab86f29f8036fbd9` | 40 |

The audit verified all four ZIP digests and matched each packaged Web module
to its staged and exported hashes. The startup pair switched to relay
after the 3000 ms grace period. The live channel closed at frames 28 and 26
on Godot 4.3 and 4.7.2, respectively. In both room types, only the affected
pair used relay and the healthy links carried direct traffic. Each room
replayed the original inputs and equal canonical state through 40 confirmed
frames. All seats issued a successful Leave with zero close errors.

### Four-seat direct-link replacement

Both dispatches used checkout `83f70f474bf9997c4245a2d3e2a45e90cca538d3`,
Firefox 157.0, Playwright 1.64.1, and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing. All four
playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh-recovery:4` | 4.3 | [15916268800](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47481383739/artifacts/15916268800) | `90eb6a2b688dfefd9d27a15b4ac72224770a13309e5e7f7b2a3e6363c4eb3a05` | 102 |
| `mesh-recovery:4` | 4.7.2 | [15917065607](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47481383739/artifacts/15917065607) | `7ce0a44556aa8ca6cd3efd6e679af992f0dacf565403d55eb6d2b8a45972919e` | 95 |
| `mesh-recovery-overlap:4` | 4.3 | [15917080426](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47481383767/artifacts/15917080426) | `2e077787f1f613b11fd6245692371f9279838df8f6bfa63bcae7719ba09e651a` | 239 |
| `mesh-recovery-overlap:4` | 4.7.2 | [15917060575](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47481383767/artifacts/15917060575) | `c96cae368671b17aefd11ed3dc7e48e9232079b135b4176c6dfd3c58b8c6a517` | 246 |

The four ZIP digests matched GitHub. The packaged Web module matched
the staged and exported hashes in each receipt. During loss, each affected
pair exchanged addressed relay inputs while the healthy links carried
direct input. Each new channel carried direct inputs both ways.
In both overlap rooms, seats 0 and 1 recovered on attempt 2 after the first
Offer was dropped. Seats 2 and 3 recovered on attempt 1. The archive
replay matched the original inputs and equal canonical state through
restoration. All seats issued a successful Leave with zero close errors.

### Repeat the qualification

Set `candidate_ref` to a remote branch or tag at the checkout to qualify.
Each dispatch covers both Godot pins. Choose the room shapes for the batch
and check the recorded head SHA on each run before auditing its archives.

```bash
for cell in mesh-recovery:4 mesh-recovery-overlap:4; do
  gh workflow run gdextension-experiment.yml --ref "$candidate_ref" \
    -f qualification=firefox -f cell="$cell" -f relay_trace=false \
    -f relay_receive=none -f release_controls=false
done
```

## Stock WebKit rooms

### Same-candidate WebKit profile

All rows used the fixed candidate checkout
`21dc610930266b236159bfd97725437b77853675` on branch
`qualify/native-candidate-21dc6109`, WebKit 27.2, Playwright 1.64.1, and stock
SignalFish `fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing.
[Run 52042375761](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761)
dispatched the profile's full configured room set. Both the Godot 4.3 and 4.7.2
Web jobs and their playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:2` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 45 |
| `mesh-close:4` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 42 |
| `mesh-recovery:4` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 102 |
| `mesh-recovery:4` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 104 |
| `mesh-recovery-overlap:4` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 261 |
| `mesh-recovery-overlap:4` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 324 |
| `relay:2` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:2` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.3 | [17948879010](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17948879010) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.7.2 | [17949555974](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042375761/artifacts/17949555974) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |

Both ZIP digests matched GitHub. Both pins produced an addon archive with
SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching `qualification.json`, each room receipt and the current target
qualification Web archive. The packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`) matched
the staged and exported hashes in every receipt. Every receipt lists the ten
configured cells. Every browser instance reports WebKit
27.2.

Every archive log hash matched its receipt. The replays matched the original
input rows and equal canonical snapshots across seats. Plain mesh and relay
rooms replayed 40 frames. `mesh-startup:4` replayed 40 frames, `mesh-close:4` 45
and 42, `mesh-recovery:4` 102 and 104, and `mesh-recovery-overlap:4` 261 and 324
on Godot 4.3 and 4.7.2. Each plain mesh room (`mesh:2`, `mesh:4`, `mesh:8`)
started on a complete mesh, carried direct traffic on every channel and listed
no relay peer. Each forced-relay room carried relay traffic, no mesh traffic and
no WebRTC channel. The startup rooms moved the blocked pair to relay on the
first tick after the 3000 ms grace, and the healthy pair stayed direct. The
close rooms opened as a full direct mesh, closed one gameplay channel on peer
index 0, then carried the affected pair on relay. Every seat reported native
expiry for a remote endpoint. The replacement rooms restored the expected pairs.
In both overlap rooms, peer indices 0 and 1 recovered on attempt 2 after the
first Offer was dropped; peer indices 2 and 3 recovered on attempt 1. Each new
channel carried direct input both ways with fresh reciprocal ICE credentials,
and the old channel and connection retired. The 4.3 `mesh-recovery:4` room
reported two send-during-close warnings; the 4.7.2 `mesh-close:4`,
`mesh-recovery:4` and `mesh-recovery-overlap:4` rooms reported two, one and two.
Every warning belongs to the injected `physical channel close` and maps to a
completed `stream-close` proof: the old channel and its single reciprocal
counterpart report `closed` and `connectionClosed`. The final peers snapshot
shows the old channel and connection retired. Every seat issued a successful
Leave.

## Stock mixed-browser rooms

### Same-candidate Chromium/WebKit profile

All rows used the fixed candidate checkout
`21dc610930266b236159bfd97725437b77853675` on branch
`qualify/native-candidate-21dc6109`, Chromium 156.0.8078.4, Playwright WebKit
27.2, Playwright 1.64.1, and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing.
[Run 52042380410](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410)
dispatched the profile's full configured room set. Both the Godot 4.3 and 4.7.2
Web jobs and their playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:2` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 46 |
| `mesh-close:4` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 43 |
| `mesh-recovery:4` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 97 |
| `mesh-recovery:4` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 105 |
| `mesh-recovery-overlap:4` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 250 |
| `mesh-recovery-overlap:4` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 220 |
| `relay:2` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:2` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.3 | [17948289699](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17948289699) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.7.2 | [17949785950](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042380410/artifacts/17949785950) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |

Both ZIP digests matched GitHub. Both pins produced an addon archive with
SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching `qualification.json`, each room receipt and the current target
qualification Web archive. The packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`) matched
the staged and exported hashes in every receipt. Every receipt lists the ten
configured cells. Browser peers alternated Chromium
156.0.8078.4 and Playwright WebKit 27.2 by peer index; the frozen game slots can
differ from those peer indices.

Every archive log hash matched its receipt. The replays matched the original
input rows and equal canonical snapshots across seats. Plain mesh and relay
rooms replayed 40 frames. `mesh-startup:4` replayed 40 frames, `mesh-close:4` 46
and 43, `mesh-recovery:4` 97 and 105, and `mesh-recovery-overlap:4` 250 and 220
on Godot 4.3 and 4.7.2. Each plain mesh room (`mesh:2`, `mesh:4`, `mesh:8`)
started on a complete mesh, carried direct traffic on every channel and listed
no relay peer. Each forced-relay room carried relay traffic, no mesh traffic and
no WebRTC channel. The startup rooms moved the blocked pair to relay on the
first tick after the 3000 ms grace, and the healthy pair stayed direct. The
close rooms opened as a full direct mesh, closed one gameplay channel on peer
index 0, then carried the affected pair on relay. Every seat reported native
expiry for a remote endpoint. The replacement rooms restored the expected pairs.
In both overlap rooms, peer indices 0 and 1 recovered on attempt 2 after the
first Offer was dropped; peer indices 2 and 3 recovered on attempt 1. Each new
channel carried direct input both ways with fresh reciprocal ICE credentials,
and the old channel and connection retired. The 4.3 `mesh-recovery-overlap:4`
room reported three send-during-close warnings; the 4.7.2 rooms reported none.
Every warning belongs to the injected `physical channel close` and maps to a
completed `stream-close` proof: the old channel and its single reciprocal
counterpart report `closed` and `connectionClosed`. The final peers snapshot
shows the old channel and connection retired. Every seat issued a successful
Leave.

### Same-candidate Chromium/Firefox profile

All rows used the fixed candidate checkout
`21dc610930266b236159bfd97725437b77853675` on branch
`qualify/native-candidate-21dc6109`, Chromium 156.0.8078.4, Firefox 157.0,
Playwright 1.64.1, and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing.
[Run 52042378219](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219)
dispatched the profile's full configured room set. Both the Godot 4.3 and 4.7.2
Web jobs and their playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:2` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 42 |
| `mesh-close:4` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-recovery:4` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 101 |
| `mesh-recovery:4` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 104 |
| `mesh-recovery-overlap:4` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 251 |
| `mesh-recovery-overlap:4` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 293 |
| `relay:2` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:2` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.3 | [17949286936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17949286936) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.7.2 | [17948568583](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042378219/artifacts/17948568583) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |

Both ZIP digests matched GitHub. Both pins produced an addon archive with
SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching `qualification.json`, each room receipt and the current target
qualification Web archive. The packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`) matched
the staged and exported hashes in every receipt. Every receipt lists the ten
configured cells. Browser peers alternated Chromium
156.0.8078.4 and Firefox 157.0 by peer index; the frozen game slots can differ
from those peer indices.

Every archive log hash matched its receipt. The replays matched the original
input rows and equal canonical snapshots across seats. Plain mesh and relay
rooms replayed 40 frames. `mesh-startup:4` replayed 40 frames, `mesh-close:4` 42
and 40, `mesh-recovery:4` 101 and 104, and `mesh-recovery-overlap:4` 251 and 293
on Godot 4.3 and 4.7.2. Each plain mesh room (`mesh:2`, `mesh:4`, `mesh:8`)
started on a complete mesh, carried direct traffic on every channel and listed
no relay peer. Each forced-relay room carried relay traffic, no mesh traffic and
no WebRTC channel. The startup rooms moved the blocked pair to relay on the
first tick after the 3000 ms grace, and the healthy pair stayed direct. The
close rooms opened as a full direct mesh, closed one gameplay channel on peer
index 0, then carried the affected pair on relay. Every seat reported native
expiry for a remote endpoint. The replacement rooms restored the expected pairs.
In both overlap rooms, peer indices 0 and 1 recovered on attempt 2 after the
first Offer was dropped; peer indices 2 and 3 recovered on attempt 1. Each new
channel carried direct input both ways with fresh reciprocal ICE credentials,
and the old channel and connection retired. No room reported a close warning,
and every seat issued a successful Leave.

### Same-candidate Firefox/WebKit profile

All rows used the fixed candidate checkout
`21dc610930266b236159bfd97725437b77853675` on branch
`qualify/native-candidate-21dc6109`, Firefox 157.0, Playwright WebKit 27.2,
Playwright 1.64.1, and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing.
[Run 52042383334](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334)
dispatched the profile's full configured room set. Both the Godot 4.3 and 4.7.2
Web jobs and their playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh:2` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:2` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:4` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh:8` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-startup:4` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-close:4` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `mesh-recovery:4` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 121 |
| `mesh-recovery:4` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 102 |
| `mesh-recovery-overlap:4` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 323 |
| `mesh-recovery-overlap:4` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 331 |
| `relay:2` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:2` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:4` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.3 | [17949398007](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949398007) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |
| `relay:8` | 4.7.2 | [17949815672](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/52042383334/artifacts/17949815672) | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | 40 |

Both ZIP digests matched GitHub. Both pins produced an addon archive with
SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching `qualification.json`, each room receipt and the current target
qualification Web archive. The packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`) matched
the staged and exported hashes in every receipt. Every receipt lists the ten
configured cells. Browser peers alternated Firefox 157.0
and Playwright WebKit 27.2 by peer index; the frozen game slots can differ from
those peer indices.

Every archive log hash matched its receipt. The replays matched the original
input rows and equal canonical snapshots across seats. Plain mesh and relay
rooms replayed 40 frames. `mesh-startup:4` replayed 40 frames, `mesh-close:4` 40
and 40, `mesh-recovery:4` 121 and 102, and `mesh-recovery-overlap:4` 323 and 331
on Godot 4.3 and 4.7.2. Each plain mesh room (`mesh:2`, `mesh:4`, `mesh:8`)
started on a complete mesh, carried direct traffic on every channel and listed
no relay peer. Each forced-relay room carried relay traffic, no mesh traffic and
no WebRTC channel. The startup rooms moved the blocked pair to relay on the
first tick after the 3000 ms grace, and the healthy pair stayed direct. The
close rooms opened as a full direct mesh, closed one gameplay channel on peer
index 0, then carried the affected pair on relay. Every seat reported native
expiry for a remote endpoint. The replacement rooms restored the expected pairs.
In both overlap rooms, peer indices 0 and 1 recovered on attempt 2 after the
first Offer was dropped; peer indices 2 and 3 recovered on attempt 1. Each new
channel carried direct input both ways with fresh reciprocal ICE credentials,
and the old channel and connection retired. The 4.3 `mesh-recovery-overlap:4`
room reported one send-during-close warning; the 4.7.2 `mesh-close:4` and
`mesh-recovery:4` rooms reported five and three. Every warning belongs to the
injected `physical channel close` and maps to a completed `stream-close` proof:
the old channel and its single reciprocal counterpart report `closed` and
`connectionClosed`. The final peers snapshot shows the old channel and
connection retired. Every seat issued a successful Leave.

### Four-seat Chromium/Firefox replacement and overlap

Both dispatches used checkout `faf41f60fd5f944cf3db0175b60d8d7c8b93f610`,
Chromium 156.0.8078.4, Firefox 157.0, Playwright 1.64.1, and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing. All four
playable room steps concluded `success`.

| Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- |
| `mesh-recovery:4` | 4.3 | [16625374228](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/48995578797/artifacts/16625374228) | `eac0d4f5cb017c5f47ec4648ffcd0975552a84664128cd8dacd23c97914ff0f4` | 103 |
| `mesh-recovery:4` | 4.7.2 | [16626615150](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/48995578797/artifacts/16626615150) | `ce6cab6eb56825c54107fa3c1f0f06de58f5ffe660f38594fb3b73cd0c0e1021` | 90 |
| `mesh-recovery-overlap:4` | 4.3 | [16625474442](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/48995593347/artifacts/16625474442) | `69d8f6c53fbab21ab73b23ca7b57401059de4bda1d985b6fa846c5fd377f16db` | 220 |
| `mesh-recovery-overlap:4` | 4.7.2 | [16626630132](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/48995593347/artifacts/16626630132) | `53a39630ea136cb5c0507e78c4b9d0deac638f1680399208221177b271050076` | 210 |

The four ZIP digests matched GitHub. Each packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`)
matched the staged and exported hashes in its receipt. Seats alternated
Chromium and Firefox in slot order.

During loss, each affected pair exchanged addressed relay inputs while the
healthy links stayed direct. Each replacement channel carried direct inputs
both ways, used fresh reciprocal ICE credentials, and the old channel and
connection closed. In the overlap room, seats 0 and 1 recovered on attempt 2
after the first Offer was dropped; seats 2 and 3 recovered on attempt 1.
The archive replay matched the original inputs and equal canonical state
through restoration. All seats issued a successful Leave with zero close
errors. The replay rejected controls for a reused ICE credential,
non-reciprocal credentials, an open old connection, a changed snapshot, a
missing Leave, a close error, the wrong replacement pair and a restored or
final peer left on relay.

```bash
for cell in mesh-recovery:4 mesh-recovery-overlap:4; do
  gh workflow run gdextension-experiment.yml --ref "$candidate_ref" \
    -f qualification=chromium-firefox -f cell="$cell" -f relay_trace=false \
    -f relay_receive=none -f release_controls=false
done
```

### Four-seat Chromium/WebKit and Firefox/WebKit replacement and overlap

Both profiles ran at checkout `02ea8f94249dea61a5a4a65999d495085237b45f` on
Godot 4.3 and 4.7.2. The rooms used Chromium 156.0.8078.4, Firefox 157.0,
Playwright WebKit 27.2, Playwright 1.64.1 and stock SignalFish
`fc75b0e0622a39d5b1536aae5729b969c18d53ce` on default timing. All eight
playable room steps concluded `success`.

| Profile | Room | Godot | Web archive | Addon SHA-256 | Confirmed frames |
| --- | --- | --- | --- | --- | ---: |
| Chromium / WebKit | `mesh-recovery:4` | 4.3 | [16644255770](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037236228/artifacts/16644255770) | `ba4dd899fba7925caf3f39c4c0e5c580698938001dcb6211fdaee14b912a4f1f` | 94 |
| Chromium / WebKit | `mesh-recovery:4` | 4.7.2 | [16643379994](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037236228/artifacts/16643379994) | `d48fb1351fb3ebebe1b27c57a92e77a96368d5c9c1d6e5f7f8c11f84a3c8e711` | 90 |
| Chromium / WebKit | `mesh-recovery-overlap:4` | 4.3 | [16643294634](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037238467/artifacts/16643294634) | `df880920844f6a5fe828fc22a1cad57421501b6eda2b73bd9840e09e2271308b` | 189 |
| Chromium / WebKit | `mesh-recovery-overlap:4` | 4.7.2 | [16643901344](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037238467/artifacts/16643901344) | `6300a410966fa637c4adfa2ae93507477b83986db59a4f39e888237bc2f1bb66` | 247 |
| Firefox / WebKit | `mesh-recovery:4` | 4.3 | [16643309697](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037240876/artifacts/16643309697) | `71f5e87061719ad11de51d318a9c0b50b8ca75a6f97924da1ed679da6c0f09b5` | 104 |
| Firefox / WebKit | `mesh-recovery:4` | 4.7.2 | [16643138827](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037240876/artifacts/16643138827) | `c60de1bcdad605f978e1288ff2c4dfd14c076ef84ebfbb9c4d26474b5f482b14` | 114 |
| Firefox / WebKit | `mesh-recovery-overlap:4` | 4.3 | [16643507329](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037243028/artifacts/16643507329) | `33315903b3af4740f7851aa8ce9717de21998581d85f8e8122d23459f36ec4af` | 230 |
| Firefox / WebKit | `mesh-recovery-overlap:4` | 4.7.2 | [16644355082](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/49037243028/artifacts/16644355082) | `c0b97e64040f1201694521601afa0797b994989b2f1dff4f3442dac2c01e0803` | 373 |

The eight ZIP digests matched GitHub. Each packaged Web module
(`9ad27d354b1eb5dc72265acadc1b747a9256789d4cad9b1bd2465c83470db77a`)
matched the staged and exported hashes in its receipt. Seats alternated
Chromium and WebKit, or Firefox and WebKit, in slot order.

During loss, each affected pair exchanged addressed relay inputs while the
healthy links stayed direct. Each replacement channel carried direct inputs
both ways, used fresh reciprocal ICE credentials, and the old channel and
connection closed. In all four overlap rooms, seats 0 and 1 recovered on
attempt 2 after the first Offer was dropped; seats 2 and 3 recovered on
attempt 1. The archive replay matched the original inputs and equal canonical
state through restoration. All seats issued a successful Leave with zero
departure errors.

The WebKit overlap rooms reported send-during-close warnings on the injected
old channels: three on Chromium/WebKit 4.3, four on Firefox/WebKit 4.3, two on
Firefox/WebKit 4.7.2, and none on Chromium/WebKit 4.7.2. Every warning maps to
a completed `stream-close` proof: the old channel and its single reciprocal
counterpart report `closed` and `connectionClosed`. The archive audit accepts
only warnings in the `physical channel close` phase with that proof, so a
departure or teardown error still fails the room.

```bash
for profile in chromium-webkit firefox-webkit; do
  for cell in mesh-recovery:4 mesh-recovery-overlap:4; do
    gh workflow run gdextension-experiment.yml --ref "$candidate_ref" \
      -f qualification="$profile" -f cell="$cell" -f relay_trace=false \
      -f relay_receive=none -f release_controls=false
  done
done
```


## Historical room coverage through run 46774423880

The table gives completed room results from the stock SignalFish server and
default room timing. A dash means no qualifying receipt was found in the
inspected artifacts. `Mesh` is direct WebRTC. `Relay` is forced SignalFish
relay. The four lifecycle columns correspond to `mesh-startup:4`,
`mesh-close:4`, `mesh-recovery:4`, and `mesh-recovery-overlap:4`. A mark names
the evidence row below. Mixed profiles alternate browsers in seat order.

| Profile | Godot | Mesh 2 / 4 / 8 | Relay 2 / 4 / 8 | Startup | Close | Replacement | Overlap |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Chromium | 4.3 | 2, 4, 8 **C** | 2, 4, 8 **C** | **C** | **C** | **C** | **C** |
| Chromium | 4.7.2 | 2, 4, 8 **C** | 2, 4, 8 **C** | **C** | **C** | **C** | **C** |
| Firefox | 4.3 | 2, 4, 8 **F** | 2, 4, 8 **F** | **F** | **F** | — | — |
| Firefox | 4.7.2 | — | 4 **FR4**, 8 **FR8** | — | — | — | — |
| WebKit | 4.3 | 2, 4, 8 **W** | 2, 4, 8 **W** | **W** | **W** | **W** | **WO** |
| WebKit | 4.7.2 | 2, 4, 8 **W** | 2, 4, 8 **W** | **W** | **W** | **W** | **WO** |
| Chromium / Firefox | 4.3 | 2, 4, 8 **CF** | 2, 4, 8 **CF** | **CF** | **CF** | — | — |
| Chromium / Firefox | 4.7.2 | 2, 4, 8 **CF** | 2, 4, 8 **CF** | **CF** | **CF** | — | — |
| Chromium / WebKit | 4.3 | 2, 4, 8 **CW** | 2, 4, 8 **CW** | **CW** | **CW** | **CW** | — |
| Chromium / WebKit | 4.7.2 | 2, 4, 8 **CW** | 2, 4, 8 **CW** | **CW** | **CW** | **CW** | — |
| Firefox / WebKit | 4.3 | 2, 4, 8 **FW** | 2, 4, 8 **FW** | **FW** | **FW** | **FW** | — |
| Firefox / WebKit | 4.7.2 | 2, 4, 8 **FW** | 2, 4, 8 **FW** | **FW** | **FW** | **FW** | — |

The original search found **102 of 120** historical stock cells, including
**20 of 120** at the current Fortress source pin. The focused Firefox runs
above came after that search. The traced receipts are listed separately.

## Checkout, package and receipt

The checkout in each row is the run's full `head_sha`. Each artifact contains
`addon.zip` and `qualification.json` for its Godot pin. The package SHA-256 must
match both `qualification.json:addon_sha256` and the room receipt's `inputs.addon`.
The receipt is `native-online/native-online.json` except for **FR4**, which uses
`native-release-controls/firefox-4/native-online.json`. **FR4** and **FR8** use
the baseline rooms in that workflow. The `delivery` and `continuation` rooms
change release timing and carry no baseline credit.

The editor receipts identify `4.3.stable.official.77dcf97d8` and
`4.7.2.stable.official.ed1daf0bf`; the browser versions and seat order are in
each result's `browser_peers`. The stock rows use Chromium 156.0.8078.4,
Firefox 157.0 and Playwright WebKit 27.2 where applicable.

| Evidence | Godot | Workflow run | Checkout | Web artifact | Addon SHA-256 |
| --- | --- | --- | --- | --- | --- |
| C | 4.3 | [46072793492](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46072793492) | `fc9d3f9eaf5ae6996023bd74612ae871e591209d` | [15234790590](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46072793492/artifacts/15234790590) | `511770e5ce4219a9ede6000f1b201116fde5846c96c12dbad3d2032341aedaf9` |
| C | 4.7.2 | [46072793492](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46072793492) | `fc9d3f9eaf5ae6996023bd74612ae871e591209d` | [15234262022](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46072793492/artifacts/15234262022) | `164008f6342d38c1ba75a1ddfe4af6b7a3d226d88567b3491a7b826300b3bebe` |
| F | 4.3 | [45251673430](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45251673430) | `f6f2f8c4302ce94e989f62ac4fc236c404098595` | [14856818512](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45251673430/artifacts/14856818512) | `677c57bf35a8985020c87fae28cd64c8a0c04b0d540f495598106b90f63a4391` |
| FR4, FR8 | 4.7.2 | [45803872317](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45803872317) | `f854b94386be28f22ec7bd2587270e13b03df506` | [15109300700](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45803872317/artifacts/15109300700) | `b03a31b0de563a8fed7417442c914822b437eb8f1031e102eb6bb5dec0861a0c` |
| W | 4.3 | [45893140490](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893140490) | `98096997bc7d6ef55377fd7fe97b9532dbd7feab` | [15152044942](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893140490/artifacts/15152044942) | `9ba932cc19509ea3a03898ca22a6576bcc4d0c3d62c6825fb30855d928f44590` |
| W | 4.7.2 | [45893140490](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893140490) | `98096997bc7d6ef55377fd7fe97b9532dbd7feab` | [15152244305](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893140490/artifacts/15152244305) | `fd6d67bb781ea55e1c1b1dd5a3468139c1f8bd72f14137089f76ec7a07e92a58` |
| WO | 4.3 | [45906785811](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45906785811) | `6a5921dbbeee740c236c1c25bb92643fb1673001` | [15158492325](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45906785811/artifacts/15158492325) | `b967b73c5fc9cfabdfac61726d7296b38aa6f1da85c6b87c3082c8d190d58577` |
| WO | 4.7.2 | [45906785811](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45906785811) | `6a5921dbbeee740c236c1c25bb92643fb1673001` | [15158323084](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45906785811/artifacts/15158323084) | `ba02d5d53ca84e92ac3681f11f718fce29caf4fba103e0c9ba05458818c79c04` |
| CF | 4.3 | [45241170239](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45241170239) | `ff7d36c1dad633d01befe0e8cb9a2288da025c7e` | [14852622388](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45241170239/artifacts/14852622388) | `4b117fe41bc4c7115566b3769985ea34b99669e3a0627c54559414a8ea716f15` |
| CF | 4.7.2 | [45251693988](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45251693988) | `f6f2f8c4302ce94e989f62ac4fc236c404098595` | [14856159118](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45251693988/artifacts/14856159118) | `387797a730dfcb95ac19a1e5bdda0512f49eac9cbdc62d84245f1609d6027a86` |
| CW | 4.3 | [45893143724](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893143724) | `98096997bc7d6ef55377fd7fe97b9532dbd7feab` | [15152609360](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893143724/artifacts/15152609360) | `6710a99b465355674c9111d7c3e618a444d37d86ff8f213e37f2637758381b31` |
| CW | 4.7.2 | [45893143724](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893143724) | `98096997bc7d6ef55377fd7fe97b9532dbd7feab` | [15153027504](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893143724/artifacts/15153027504) | `b9c783c1254bc8bc1d3b6c2c39e102bb40bc6604851bf2b93bd5356f402c8331` |
| FW | 4.3 | [45893146630](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893146630) | `98096997bc7d6ef55377fd7fe97b9532dbd7feab` | [15153086911](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893146630/artifacts/15153086911) | `5ba18f1b19f836459919b437e13410f14f593cf6abb4a0dd95e34453784c5e02` |
| FW | 4.7.2 | [45893146630](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893146630) | `98096997bc7d6ef55377fd7fe97b9532dbd7feab` | [15151964669](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45893146630/artifacts/15151964669) | `bb61e357b37293608331ba065402a57c68819652e1b8c11ba9b89190505f66bd` |

**C** used the current Fortress pin `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d` (wire v6). The other stock
rows used `d124c89080004d96971a629bb0427056ee1805e3` (wire v2). The later
[Chromium smoke run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46774423880)
used wire v6 and covers only `mesh:2` on each pin.

Overall workflow failure can coexist with a complete receipt on the other
Godot pin. **F** and **CF** use only the passing job's Web archive. In the
[Firefox run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45251673430/artifacts/14857670837)
Godot 4.7.2 emitted passing direct, startup, close and two relay room logs
before `relay:8` failed. The launcher at that checkout writes the
package-bound receipt only after the requested rooms finish and the input
inventory is checked again. The isolated logs are useful for reruns. Only
**FR4** and **FR8** meet the historical receipt criteria for Firefox 4.7.2.

### Traced relay and failed receipts

On wire v6 at checkout `dadb0b33b8a2c00e95569d4b94f3ce4a2aa45fb5`, these
`native-online/native-online.json` receipts cover eight seats under tracing,
with an instrumented server and browser receive hooks. The workflow
archive omitted the request-marker file referenced by each receipt.
The stock matrix above does not use these artifacts.

| Profile | Run | 4.3 Web artifact | 4.7.2 Web artifact |
| --- | --- | --- | --- |
| Firefox | [46330555844](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46330555844) | [15338161941](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46330555844/artifacts/15338161941) | [15338326053](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46330555844/artifacts/15338326053) |
| Chromium / Firefox | [46332038952](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46332038952) | [15338503040](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46332038952/artifacts/15338503040) | [15338109274](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46332038952/artifacts/15338109274) |

The [previous attempt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46330546087/artifacts/15338062370)
had the same checkout and labeled the 4.3 cell `relay:8`. Its receipt records
`passed: false` and no completed results. The run label gives it zero credit.

## Search scope

The audit enumerated 161 runs of `gdextension-experiment.yml` through
`46774423880` inclusive. It listed Web artifacts for every full, mesh or
mesh-lifecycle run labeled Firefox, WebKit or a mixed profile, regardless of the
workflow conclusion. It also inspected the cited Chromium baseline and smoke,
stock relay comparisons in runs `45803872317` and `45803872539`, the three
wire-v6 trace runs above, and the older Chromium baseline `45262081011`.
The audit verified the digests of 134 Web artifacts. Of those, 47 contained
room receipts, with 55 receipts in total. An expired
archive or an incomplete room receipt cannot establish coverage.

To repeat the search, list runs with
`gh api --paginate 'repos/{owner}/{repo}/actions/workflows/gdextension-experiment.yml/runs?per_page=100'`.
Read each selected run's Web artifact metadata with
`gh api --paginate 'repos/{owner}/{repo}/actions/runs/<run>/artifacts?per_page=100'`.
Filter for names ending in `-web` and verify each available ZIP before using
its receipt.

## Audit a room archive

Download the exact artifact ID with authenticated GitHub CLI and verify the
GitHub ZIP digest before reading its members. This example uses **C** on
Godot 4.3. For other stock rows set the artifact, checkout, receipt path and
expected room list independently of the downloaded receipt. Set the exact
engine string, pin and browser profile from the matrix. Supply the expected
version of each browser in the profile as a JSON object keyed by browser name.

```bash
set -euo pipefail
repo=Ambiguous-Interactive/fortress-rollback-godot
artifact=${artifact:-15234790590}
checkout=${checkout:-fc9d3f9eaf5ae6996023bd74612ae871e591209d}
pin=${pin:-4.3}
engine=${engine:-4.3.stable.official.77dcf97d8}
profile=${profile:-chromium}
browser_versions=${browser_versions:-'{"chromium":"156.0.8078.4"}'}
cells=${cells:-mesh:2 mesh:4 mesh:8 relay:2 relay:4 relay:8 mesh-startup:4 mesh-close:4 mesh-recovery:4 mesh-recovery-overlap:4}
member=${member:-native-online/native-online.json}
zip=".cache/native-browser-audit/$artifact.zip"
mkdir -p "$(dirname "$zip")"
metadata="$(gh api "repos/$repo/actions/artifacts/$artifact")"
jq -e --arg checkout "$checkout" \
  '.expired == false and .workflow_run.head_sha == $checkout' <<<"$metadata" > /dev/null
digest="$(jq -er .digest <<<"$metadata")"
gh api "repos/$repo/actions/artifacts/$artifact/zip" > "$zip"
printf '%s  %s\n' "${digest#sha256:}" "$zip" | sha256sum -c -
addon="$(unzip -p "$zip" addon.zip | sha256sum | cut -d ' ' -f 1)"
source="$(git show "$checkout:docs/reference/pins.json" | jq -er .sources.fortress.revision)"
pins="$(git show "$checkout:docs/reference/pins.json" | sha256sum | cut -d ' ' -f 1)"
unzip -p "$zip" qualification.json | jq -e --arg addon "$addon" --arg pin "$pin" --arg source "$source" '
  .target == "web" and .version == $pin and .addon_sha256 == $addon and .fortress_revision == $source'
unzip -p "$zip" "$member" | jq -e --arg addon "$addon" --arg engine "$engine" \
  --arg profile "$profile" --argjson versions "$browser_versions" \
  --arg cells "$cells" --arg source "$source" --arg pins "$pins" '
  ($profile | split("-")) as $browsers | ($cells | split(" ") | sort) as $expected |
  select(($expected | length) > 0 and ($expected | unique) == $expected and
         .passed == true and .inputs.addon == $addon and .engine == $engine and
         .browser_pair == $profile and .control == null and .inputs.relay_trace_build == null and
         ((has("source_revision") | not) or .source_revision == $source) and
         ((.inputs | has("pins") | not) or .inputs.pins == $pins) and
         (.cells | type) == "array" and (.cells | sort) == $expected and (.results | type) == "array" and
         ([.results[] | .route + ":" + (.players | tostring)] | sort) == $expected) |
  select(all(.results[];
    . as $room | $room.passed == true and $room.releaseDelay == null and
    ($room.players | type) == "number" and ($room.compared_frames | type) == "number" and
    $room.compared_frames >= 40 and ($room.compared_frames | floor) == $room.compared_frames and
    ($room.browser_peers | type) == "array" and ($room.browser_peers | length) == $room.players and
    all($room.browser_peers | to_entries[];
        .key == .value.index and .value.name == $browsers[.key % ($browsers | length)] and
        (.value.version | type) == "string" and (.value.version | test("\\S")) and
        .value.version == $versions[.value.name]))) |
  {engine, browser_pair, passed, cells: (.results | length)}'
```

Output for **C**, shortened to one line per result

```text
.cache/native-browser-audit/15234790590.zip: OK
true
{"engine":"4.3.stable.official.77dcf97d8","browser_pair":"chromium","passed":true,"cells":10}
```

For a negative control, save the example as `audit-native-browser.sh` and
run the failed 4.3 relay attempt with its observed profile and checkout.

```sh
if artifact=15338062370 checkout=dadb0b33b8a2c00e95569d4b94f3ce4a2aa45fb5 \
  profile=chromium-firefox browser_versions='{"chromium":"156.0.8078.4","firefox":"157.0"}' \
  cells=relay:8 bash audit-native-browser.sh; then
  exit 1
else
  test "$?" -eq 4
fi
```

The archive and package checks print `.cache/native-browser-audit/15338062370.zip: OK`
and `true`, then the room check exits `4` without a result.

A run from a different checkout remains historical even when the engine
and Fortress pins match. Candidate qualification also needs the reported log
and export evidence bound to the candidate as specified in the
[release checklist](verification-policy.md#release-checklist).

For a single stock room on the current witness, verify the room log too.
Use the checkout and ZIP from the archive audit and pass the selected room
as `cell`. Replay with the comparator from that checkout. The receipt
inventories the temporary export by file hash.
The upload retains that inventory, the addon and the logs. Compare the
native Web module in the addon against its hashes in both `staged` and
`export` before crediting the room to that package.

For a direct room, check each peer's open gameplay channels and traffic in
the room log. For forced relay, require positive `wire.counts.relay`, zero
`wire.counts.mesh`, and no open gameplay channel. The keys in each peer's
`wire.relayInputRecipients` and `wire.relayInputSenders` must exactly match
the other frozen seats' UUIDs without hyphens. Stock rooms also collect `wire.relay_trace`
counters in the browser. For stock qualification, verify that the dispatch
disabled tracing and the receipt has no `inputs.relay_trace_build` hash.
The `results[].peers` array is ordered by browser peer index; `peer.slot` is
the frozen game slot and can differ. The close and replacement instructions
below use peer indices.

For `mesh-startup:4`, verify that the two affected seats started on relay
after crossing the 3000 ms grace period. For `mesh-close:4`, compare `direct`,
`afterClose` and `peers`. Verify a full direct mesh before the loss, then the
closed gameplay channel at both ends of the affected link. Require the
confirmed history to extend past the close and the healthy channels to
carry traffic after it. From `afterClose` to `peers`, require the affected
pair's `wire.relayInputRecipients` and `wire.relayInputSenders` counts to
increase for each other. In both rooms, verify that the relay input sender
and recipient sets contain exactly the other seat for each affected seat
and are empty for the unaffected seats. All four seats must keep their
original slots. The later forced outage in `mesh-close:4` must report native
expiry at all four seats.

A browser send warning is accepted only when it belongs to the injected
`physical channel close` phase and `closeProofs` joins it to a `stream-close`
proof on the closed reciprocal channel; a departure or teardown error fails
the room. For a replacement room, the room records one successful Leave per
seat in `departureCommands`, and the final `peers` snapshot must show the old
channel and connection retired. Check the hosted room step's conclusion too.
Its live teardown waits for every page to go offline and every observed
WebSocket and WebRTC channel to close.

Godot's `ERROR: Method/function failed. Returning: ERR_UNAVAILABLE` read is
accepted only in `close_diagnostics` with `accepted: true`, `phase` equal to
`physical channel close`, the exact engine text, and one endpoint role set:
`initiator: true, recipient: false` on the page that issued `close_link`, or
`initiator: false, recipient: true` on the peer whose channel was closed.
`target_index` and `target_uuid` must name the other endpoint of that injected
pair, and `closed_channel_state: 1` is read from the initiating page's pre-close
channel record. The diagnostic page must belong to a pair in
`recoveryEvidence.pairs`, and the room must pass its close, recovery and
history checks. The production wrapper continued only after its empty-buffer,
non-local source UUID and absent-peer guards held; a guard failure would have
ended the session before this audit. That guard proof is indirect: the receipt
records the room pass, not the guard values. A failed room keeps the diagnostic
with `accepted: false` and without the target or channel fields. The line stays
fatal in another phase, on a page outside the injected pair, or with another
text.

For `mesh-recovery:4`, require one replacement for seats 0 and 1. For
`mesh-recovery-overlap:4`, require replacements for seats 0 and 1 and seats
2 and 3. Read the expected pairs from the selected room shape before
checking `recoveryEvidence.pairs`. In the overlap room's `afterClose`
snapshot, both pairs must use relay before either Offer is released.
Each recovering seat's addressed send and receive input counts must exceed
its `recoveryEvidence.relayAtOffer` counts during loss. Confirm that healthy
links stay direct.

Match each pair's old channel to `direct` and its replacement to `restored`.
Require closure of the old channel and connection, fresh reciprocal ICE
credentials, and direct inputs in both directions on each new channel. The
delivered Offer must name the new ICE credential. In the overlap room the
first pair must recover after the dropped first Offer. Check the frozen
roster across all stages. Replay at least 40 confirmed frames and through
two frames beyond the latest simulation frame in `restored`.
The checkout's `assertRecoveredRoom` verifies further
direct progress through final history capture. Check the expected pair list
before calling it because it uses the pairs supplied in the receipt.

```bash
set -euo pipefail
log="${cell/:/-}.log"
expected="$(unzip -p "$zip" native-online/native-online.json | jq -er --arg log "$log" '.logs[$log]')"
actual="$(unzip -p "$zip" "native-online/$log" | sha256sum | cut -d ' ' -f 1)"
test "$expected" = "$actual"
unzip -p "$zip" "native-online/$log" | node -e '
  const assert = require("node:assert/strict");
  const { readFileSync } = require("node:fs");
  const { compareHistory } = require("./scripts/reference/browser/native_online.cjs");
  const { assertRecoveredRoom } = require("./scripts/reference/browser/native_recovery.cjs");
  const { direct, afterClose, restored, peers, recoveryEvidence, compared_frames, route, players,
    atClose, closeErrors, closeProofs, close_diagnostics = [], departureCommands } = JSON.parse(readFileSync(0, "utf8"));
  const cell = process.argv[1];
  assert.equal(route + ":" + players, cell);
  for (const error of closeErrors) {
    assert.equal(error.phase, "physical channel close", "browser warnings belong to the injected close");
    assert.equal(error.text, "Error sending binary data through RTCDataChannel.");
    const proof = closeProofs.find(entry => entry.index === error.index
      && entry.channel === error.channel && entry.attempt === error.attempt);
    assert.equal(proof?.proof, "stream-close", "the WebKit warning maps to a stream-close proof");
    assert.ok(proof.sender?.closed, "the warning sender channel closed");
    assert.equal(proof.counterparts?.length, 1, "the warning maps to one reciprocal channel");
    assert.ok(proof.counterparts.every(counterpart => counterpart.closed),
      "the warning maps to one closed reciprocal channel");
  }
  for (const diagnostic of close_diagnostics) {
    assert.equal(diagnostic.accepted, true, "the engine read was accepted during recovery");
    assert.equal(diagnostic.text, "ERROR: Method/function failed. Returning: ERR_UNAVAILABLE");
    assert.equal(diagnostic.phase, "physical channel close", "the engine read belongs to the injected close");
    assert.equal(typeof diagnostic.initiator, "boolean", "the diagnostic records the initiating endpoint role");
    assert.equal(typeof diagnostic.recipient, "boolean", "the diagnostic records the reciprocal endpoint role");
    assert.equal(diagnostic.initiator !== diagnostic.recipient, true, "the diagnostic belongs to one endpoint role");
    assert.equal(diagnostic.recovery, true, "the diagnostic requires the recovery room");
    assert.equal(diagnostic.closed_channel_state, 1, "the target channel was open before the close");
    assert.ok(recoveryEvidence, "accepted diagnostics belong to a recovery room");
    const pair = recoveryEvidence.pairs.find(({ slots }) => slots.includes(diagnostic.index));
    assert.ok(pair, "the diagnostic page belongs to an injected pair");
    const [closer, recipient] = pair.slots;
    assert.equal(diagnostic.closed_channel_state, atClose[closer].closed_channel_state,
      "the diagnostic channel state matches the initiating page's pre-close snapshot");
    assert.equal(diagnostic.initiator, diagnostic.index === closer, "initiator marks the closing page");
    assert.equal(diagnostic.recipient, diagnostic.index === recipient, "recipient marks the closed peer");
    assert.equal(diagnostic.target_index, diagnostic.index === closer ? recipient : closer,
      "the diagnostic names the other endpoint of the injected pair");
    assert.equal(diagnostic.target_uuid, direct[diagnostic.target_index].uuid,
      "the diagnostic names the reciprocal peer");
  }
  if (cell === "mesh-recovery:4" || cell === "mesh-recovery-overlap:4") {
    const pairs = cell === "mesh-recovery:4" ? [[0, 1]] : [[0, 1], [2, 3]];
    assert.deepEqual(recoveryEvidence.pairs.map(pair => pair.slots), pairs);
    const targets = pairs.flatMap(([a, b]) => [b, a]);
    assert.deepEqual(recoveryEvidence.targets, targets);
    const old = recoveryEvidence.pairs.flatMap(pair => pair.old);
    assert.ok(Array.isArray(afterClose) && afterClose.length === players, "room snapshot before Offer release");
    for (const [seat, target] of targets.entries()) {
      assert.deepEqual(afterClose[seat].relay_peers, [direct[target].uuid]);
      assert.equal(afterClose[seat].wire.sctp.find(link => link.index === old[seat].index)?.closed, true, "original channel closed");
    }
    for (const { offerer } of recoveryEvidence.pairs) {
      assert.equal(afterClose[offerer].wire.recovery.released, 0, "all pairs are on relay before Offer release");
    }
    assert.ok(Number.isInteger(compared_frames) && compared_frames >= Math.max(40, ...restored.map(peer => peer.frame + 2)));
    for (const { slots, old: prior, replacement } of recoveryEvidence.pairs) {
      for (const [offset, index] of slots.entries()) {
        const link = replacement[offset];
        assert.notEqual(link.local, prior[offset].local, "replacement uses a fresh local ICE credential");
        assert.notEqual(link.remote, prior[offset].remote, "replacement uses a fresh remote ICE credential");
        assert.ok(link.inputsSent > 0 && link.inputsReceived > 0, "direct input flows both ways on the replacement");
        const retired = peers[index].wire.sctp.find(record => record.index === prior[offset].index);
        assert.ok(retired?.closed && retired.connectionClosed, "the old channel and connection retire");
      }
      const [left, right] = replacement;
      assert.equal(left.local, right.remote, "the replacement pair has reciprocal credentials");
      assert.equal(left.remote, right.local, "the replacement pair has reciprocal credentials");
    }
    for (const peer of restored) assert.deepEqual(peer.relay_peers, [], "the restored room is fully direct");
    for (const peer of peers) assert.deepEqual(peer.relay_peers, [], "the final room is fully direct");
    assert.deepEqual(departureCommands.map(({ index }) => index).sort((a, b) => a - b), [0, 1, 2, 3], "one Leave per seat");
    assert.ok(departureCommands.every(({ published }) => published.code === 0 && published.state === "offline"),
      "every Leave succeeded");
    assertRecoveredRoom(direct, restored, peers, recoveryEvidence);
  }
  compareHistory(peers, compared_frames);
  console.log(`Replayed ${compared_frames} confirmed frames for ${peers.length} seats`);
' "$cell"
```

## Remaining acceptance

- [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39)
  owns the same-candidate browser matrix. All six profiles are recorded at
  candidate `21dc610930266b236159bfd97725437b77853675` in the
  [Chromium profile](#same-candidate-chromium-profile),
  [Firefox profile](#same-candidate-firefox-profile),
  [WebKit profile](#same-candidate-webkit-profile),
  [Chromium/Firefox profile](#same-candidate-chromiumfirefox-profile),
  [Chromium/WebKit profile](#same-candidate-chromiumwebkit-profile),
  and [Firefox/WebKit profile](#same-candidate-firefoxwebkit-profile).
- [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75)
  owns native path restoration and mixed-path recovery. The hosted close case
  checks actual link loss, relay continuation and terminal expiry. Replacement
  checks a new direct connection and overlap requires two replacements.
  The [four Firefox rooms](#four-seat-direct-link-replacement), the
  [four Chromium/Firefox rooms](#four-seat-chromiumfirefox-replacement-and-overlap),
  and the
  [eight Chromium/WebKit and Firefox/WebKit rooms](#four-seat-chromiumwebkit-and-firefoxwebkit-replacement-and-overlap)
  complete the four-seat replacement and overlap matrix. #75 continues to own
  live relay congestion, asymmetric routes under sustained load, and terminal
  SDK room/incarnation changes with #38.
- [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38)
  owns suspension, server restart and room-incarnation outcomes outside those
  four room modes. The
  [same-channel resume witness](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/667),
  [ICE failure](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/612)
  and [ICE restart](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/638)
  have their own acceptance.
- [#498](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/498),
  [#542](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/542)
  and [#561](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/561)
  own relay expiry and warmup investigations.
  [#457](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/457)
  tracks physical Safari separately from Playwright WebKit on Linux.
