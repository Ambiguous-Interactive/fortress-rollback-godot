# Actual P2P gameplay oracle

Run the source and Godot multiplayer gate with either pinned editor:

```sh
python3 scripts/oracle/p2p_launch.py --godot godot --offline
```

To reproduce the ordinary grouped lane's P2P cases, pass
`--mesh-only main --case-jobs 2` to `p2p_launch.py`. For the wrap and lifecycle
lane, pass `--wrap-part 2 --include-lifecycle --case-jobs 2` to `p2p_wrap_launch.py`.
Both launchers keep receipt order and run the shared process controls after the
workers finish.
Use `--case-jobs 1` for serial execution.

This P3/P4 development harness executes the pinned upstream
`P2PSession` and the shipped `FortressPeerSession`. It is separate from the
sync-test oracle and the P2 handshake oracle. Rust remains a development tool;
the addon has no native extension or Rust dependency. The published
supported-profile matrix for the whole initial P2P scope, its declared
exclusions and the reproducible zero-unexplained-divergence report live in
[the P2P profile report](reference/p2p-profiles.md).

Run the [pinned upstream fleet schedule](reference/p2p-fleet.md) with
`--fleet` to compare its translated loss and recovery on either pinned editor.
Use `--wide-pressure` for the [eight-endpoint byte queue witness](reference/p2p-fleet.md#eight-independent-peers-with-64-byte-inputs).

## Raw source revision

The standalone validator can check a saved upstream trace from an explicitly
selected source revision:

```sh
python3 scripts/oracle/p2p_validate.py --source --source-revision "$source_sha" \
    --scenario scenario.json < source.json
```

Use the SHA of the source used to build the observer. The standalone validator
defaults to the historical version-2 source. The runtime launcher selects the
reviewed version-6 source from the pin manifest.
It checks the reported revision and every raw header before comparing packet
semantics. Version 6 requires a checksum basis token as an exact unsigned
64-bit integer. The fixed-membership oracle requires a zero token. Post-drop
tokens belong to coordinated-drop evidence, where the frozen slots and commit
cut supply the basis. Duplicate JSON keys are rejected before projection.

## Low prediction windows

The shared comparison accepts windows 2 through 128 with sufficient queue
capacity. The zero- and one-frame corpus uses solo endpoints and uniform
construction delay. It compares two endpoints at windows zero and one, each
with delay zero and two, and three through eight endpoints at window one
with delay two. Delay stays fixed, and each schedule ends before timers fire.

Each case exercises every directed input and acknowledgement path and
requires aligned canonical state and confirmed progress. The receipt
records the blocked step, intervening input receipt and successful advance
at that same frame. The two-endpoint window-one delay-two case deliberately
withholds peer one's inputs to reach the cap at peer zero. Its measured
stall, receipt and admission are operations 1, 5 and 11. The ten cases
compare 3,568 operations and 3,112 packets per engine. The frontier
mutation must fail at the modified operation's confirmation field.

The `mesh_2_window_1_delay_0_recovery` case extends the
[withheld-input replay](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/572)
through the first successful retry. At operation 12 the admission frontier
is frame zero. Staging the local row raises reported confirmation to frame
one. Both runtimes issue LOAD 0, ADVANCE 0 and SAVE 1, then stay at frame one.
Their repaired state bytes are `0100000079000000f200000068004e6755000000`.
Operation 13 advances with the staged `44000000` sample and sends no duplicate
input. A control inserts that advance at operation 12 and requires rejection.
The expert peer test also rejects a changed retry sample and resumes with an
empty sample list, comparing the resulting state against independent play.

### Source-only profile audits

The Rust source adapter provides an explicit mode for excluded profiles.

```sh
.cache/reference/target/debug/p2p --profile-audit < low-window-scenario.json
```

This mode accepts windows zero through eight and executes the same upstream
sessions. Its raw output preserves the scenario for a source-only audit.
The normal gate rejects excluded profiles in the shared grammar and runs
the two explicit source-only controls twice in fresh processes.

## Actual session boundary

Every peer machine is an actual upstream session with local slots and remote
slots for the other machines. An optional scenario `layout` lists how many
local slots each machine owns, so `layout: [2, 2]` is a four-player couch
mesh of two machines; an omitted layout stays one local slot per endpoint,
which keeps every earlier fixture's meaning. Step and poll operations address
one local slot; the driven session is the slot's owning machine. Delivery and
packet attribution stay per machine address. Godot independently exchanges
encoded production handshake packets. Neither side receives a forged
running-state flag, callback plan, predicted input or confirmation result.

The submitted scheduler contains `step(peer, now_us, bytes)`,
`poll(peer, now_us)` and `deliver(observed_packet_id, now_us)` operations.
Schedules are generated from observed outgoing packet inventories. Input samples
are submitted explicitly; observed requests never choose Godot game callbacks.
An optional scenario `input_width` sets every session's fixed input width in
bytes from the compared set {1, 4, 32, 64}. An omitted field stays four bytes.
The Rust adapter dispatches the configured fixed tuple width at startup and
verifies its exact bytes with the pinned source codec. The Godot
peer session, neutral input, codec limits and flight-row slicing follow the
same field. The advance fold — one XOR per byte at position `index % 4` — is
exactly the little-endian u32 read at the default width, so the earlier
corpus's arithmetic is unchanged, and both engines implement the same fold for
wider rows. Wide samples vary every byte deterministically and keep each byte
nonzero, so the fold contribution lives in the tail bytes as well and an
engine that ignores them cannot match the confirmed history.

A partially staged machine records the pinned engine's missing-input refusal:
source `advance_frame` errors `MissingLocalInput` and retains its staged local
inputs across the failed advance, while Godot's production step refuses an
incomplete local row atomically before staging or polling. The trace driver
therefore buffers each machine's earlier step bytes and re-submits them once a
step completes the machine's coverage, mirroring the upstream retention; a
successful advance consumes the whole row and clears the buffer on both sides.
Because the pinned engine polls remote clients before its missing-input gate,
the driver also polls once after a refused step, so timer service stays inside
the refused operation's record on both sides.
Runtime delay raises are rejected under an explicit layout because production
`set_input_delay` is UNSUPPORTED with several local players. Lifecycle events
and metric records use endpoint indices, including the divergent endpoint
specified by a scenario. The Rust adapter reads each remote endpoint's stats
through its first registered slot. Godot reads the same endpoint's address.

A source delivery queues a real message, then calls `poll_remote_clients()`.
That API both receives messages and services endpoint timers. Its Godot boundary
is `receive_and_poll(packet, attributed_sender, now_us)`. Retry gossip uses the
receipt bank from before delivery, as upstream polls endpoint timers before
handling their input events in the session. Input retention precedes ACK
publication; every timer service and outgoing packet remains observed. Step invokes source
`add_local_input`/`advance_frame` and Godot's production Driver facade.
A source input flight packs one flat row per frame with one input of the
scenario's configured width per
slot the sender owns, in ascending slot order, and the receiver splits each
decoded row across the sender endpoint's handles; the semantic projection
carries that owned-slot list and the full-width rows, and the Godot driver
slices rows by the encoded player count.

The injected clock starts at zero and advances only through submitted integer
microseconds. Each upstream peer has an explicit protocol RNG seed. A clock
origin supplies the upstream Instant representation; real elapsed time does not
choose a delivery or simulation frame. The original P3 scenarios explicitly disable Godot lifecycle controls and set
source quality and keepalive intervals outside their schedules. Optional
`lifecycle` settings enable actual P4 timers and source `DesyncDetection`.
They specify quality, keepalive, notify and timeout intervals in integer
microseconds, a checksum interval in frames, and an optional divergent peer.
The divergent peer starts with one changed accumulator byte in both applications.
Hot join and graceful membership changes remain outside this gate.

## Compared observations

Every operation preserves its addressed peer, current frame before and after,
actual `confirmed_frame`, ordered save/load/advance callbacks, all input bytes
and confirmed/predicted statuses, canonical application bytes, 16-byte checksum,
application events and outgoing packet IDs. Every outgoing gameplay packet
retains its sender/destination and semantic input or ACK fields: start frame,
ACK frame, player slot, exact frame bytes, and every connection-status slot,
including epoch and disconnected flags.

The source retains raw serde messages as well. Semantic decompression calls the
actual upstream `network::compression::decode_with_max_len`; every flight row
XOR-deltas against the destination's last-ACKED row exactly as the pinned
encoder does, so the adapter tracks one pending queue per directed endpoint:
flights join the sender's queue at creation, and a carried `ack_frame` pops the
receiving endpoint's own pending rows when the packet is delivered — not when
it is created. The initial reference is the upstream zeroed row. A second
source-process validation replays the scenario's operations, re-decodes every
raw compressed packet at its delivery-time reference and requires exact
semantic agreement. The Godot side decodes actual production codec bytes.
Compression bytes and packet header layout differ intentionally between Rust
and Godot; exact gameplay semantics remain compared.

Two narrow API differences are explicit. Upstream's first advance emits two
identical initial saves; comparison removes exactly one adjacent identical
initial save at frame zero. All other saves remain ordered and compared,
including the save at a stalled prediction boundary. Upstream reports a stalled
step as successful with an unchanged frame, while the Godot Driver reports
`PREDICTION_STALL`; only the source observation maps successful unchanged
steps to that error. Godot must report the explicit stall code; null or the
source error spelling on the Godot side fails comparison. Both exceptions apply
only to source observations.

Upstream emits no application event for ordinary input arrival. Godot's
`inputs_received` extension events are retained in a separate inventory with
strict field/type validation. Unknown extension events fail the gate. They do
not count as upstream event parity; endpoint tests own their emission contract.

## Coverage and negative controls

The original gameplay corpus has 26 scenarios: every mesh size 2 through 8, each with delay zero
and delay two; and loss, reorder/duplicate, prediction stall/recovery and retry
cases for 2, 4 and 8 peers. Loss drops the first input and ACK flight. Retry
checks exactly 200000 microseconds versus 200001, then drops ACKs and checks the
next exact interval and interval-plus-one. Duplicate packets do not manufacture
new input progress. Thirteen two-peer scenarios exercise windows two through
nine, 64, 127 and 128. Window 128 runs with 4-, 32- and 64-byte inputs.
For each window and width, the receipt names the last admissible speculative advance,
the first blocked call and its first staged input packet, and a blocked
retry that sends nothing. The receipt links the remote frame-zero sample
to its original packet, delivery and acknowledgement. The peer stays at
the cap even with frame zero confirmed. The requests load frame zero and
resimulate exactly the withheld prefix. The first resumed step loads
frame one, consumes the staged sample once and ends at the next frame.
Both peers confirm through at least the last initially speculative input
frame. Full mesh receipts require these observations from both runtimes
once per profile, alongside canonical-state and packet comparison.
Controls reject premature advancement, early or duplicate publication,
an incorrect delivery, a missing LOAD and an extra resumed advance.
At window 128, a 258-row input queue fits the peer's required history and input
lead. All three schedules deliver and acknowledge the first 128 outbound
samples before the first blocked call. The 32- and 64-byte cases drain at
32- and 16-row intervals, respectively. The receiving peer withholds its own
inputs until after the blocked retry.
After the first resumed advance, the lagging peer supplies its remaining
original samples and the leading peer repairs them together.
The three `mesh_<2,4,8>_window_8` schedules compare ordinary delivery at
window eight. Four multi-local layout scenarios compare couch co-op machines that
own several local slots: `mesh_4_couch_2x2` and `mesh_6_split_2x2x2` compare
ordinary schedules where every machine's advance happens on the step that
completes its local row, `mesh_4_couch_loss` recovers dropped round-zero
flights through later batch flights, and `mesh_4_couch_stall` withholds the
couch machine's flights until the solo machine exhausts its prediction window,
then releases them reversed for a rollback-to-zero recovery with both machines
converging on the same confirmed frame. Negative controls for layout scenarios
also drop an owned slot from a flight's player list and flip a non-leading
input chunk. Four non-default input-width scenarios compare the width axis:
`mesh_2_width_1` holds the smallest supported row, `mesh_4_width_1_loss` runs
the loss fault under it, `mesh_4_width_32` carries one 32-byte input per slot,
and `mesh_8_width_32_window_8` holds the default prediction window
at the wide width and full mesh size. `width_row` and `width_tail` negative
controls flip a wide row's leading and final byte, and the scenario grammar
rejects unsupported widths
and step payloads whose length differs from the configured width. Full meshes use the upstream gossip minimum for confirmation;
voluntary idle confirmation can lag the last locally received frame until another
input packet carries updated gossip. Exhausted-window recovery is separately
covered by `tests/unit/test_stalled_gossip.gd`: drained three/eight-peer meshes,
dropped/reordered status carriers, repeated ACK drainage, unchanged stalled samples
and missing actual input. The automatic session predicate follows pinned
`p2p_session.rs::gossip_holds_confirmation_below_receipts`; the endpoint repeats
one acknowledged input under the strict `protocol/mod.rs` nudge gates. This is a
source audit plus production Godot regression, not a separately executed Rust
reproduction of that schedule. The original differential corpus does not claim
voluntary idle convergence or disconnect-agreement nudge parity.

The callback game is the existing stateful reference game: accumulators,
seeded RNG and pending events are saved and restored. Validation reconstructs
its canonical callback states and independently checks each confirmed input
against the original submitted input history, including the delayed neutral
prefix. A temporal mutation swaps the first two confirmed samples, recomputes
consistent callback states and checksums, and preserves every final peer state.
It must still fail at operation zero's confirmed prefix.

The `mesh_2_delay_0` process controls require different speculative bytes
after each peer advances frame zero. Both peers must replay frame zero to
the same canonical bytes once it is confirmed. The standalone comparator
accepts that trace and rejects changes to callback order and input status.
A changed confirmed callback byte must report the operation, peer, request frame, byte
offset and both byte values with either a stale or a recomputed checksum.
A separate unit control forces a checksum collision and still requires byte
comparison.

Both programs run twice in fresh processes. Standalone scenario validation
rejects empty work, unknown fields, wrong input widths and malformed numeric
values. Python validates embedded scenarios and every nested trace field before
comparison, rejecting boolean/float aliases. Godot also scans original JSON
numeric tokens before parsing and canonicalization, rejecting decimal and
exponent notation while preserving quoted strings and escapes. Real subprocess
controls cover float and null numeric fields through both standalone programs,
malformed Rust/Godot input, omitted completion records, unknown events, altered
confirmation, plausible JSON followed by nonzero exit, and corrupted compressed
bytes through the actual upstream decoder. Controls require their intended
diagnostic and exit code rather than accepting unrelated engine parse errors.

### Time and delivery acceptance

On each Godot pin, grouped qualification at `5e7d4186` ran 105 P2P cases
twice per runtime against Fortress `25e8020d`. The lane receipts cover
127,623 operations, 108,076 source packets, 1,210 case controls and 274
process controls per pin. Their recorded execution identities stayed unchanged.
All 315 schedule and trace digests matched across the pins.
[Grouped qualification](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46203260375)

Run a focused comparison and inspect the receipt and clock rejection on each
editor pin. The control changes only the first operation's time so the
first two timestamps decrease from 3 to 2 microseconds.

```sh
python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" --case mesh_2_delay_0 --output "$out"
jq -c '[.complete, .passed, .cases[0].operations, .cases[0].packets,
  (.process_controls | index("malformed_backward_time") != null)]' "$out/receipt.json"
sha256sum "$out/receipt.json"
```

The original schedule compares 38 operations and 24 packets. Both standalone
programs exit with status 2 and report `protocol clock regressed`.
The other process controls reject
truncation, changed confirmation and events, foreign source revisions and a
complete stream followed by exit 7. The rotating-fault witness rejects a LOAD
moved after the corrected advance.


## First-divergence shrinking

When a comparison disagrees, the launcher minimizes the submitted schedule
before failing. It truncates at the operation or packet the comparison names,
then removes remaining operations one at a time. Each accepted reduction must
reproduce the original diagnostic after operation or packet renumbering.
Deliveries stay anchored to the operation that produced
their packet: removing a producer also removes its dependent deliveries, and
every surviving reference is re-ranked against the shortened schedule. Check its
producer operation, send ordinal, route and packet kind against the actual
source trace before probing Godot and during repeated confirmation. The reducer
counts each schedule and retained origin mapping against one bounded probe budget.
It does not retry a rejected pair.
After removing operations, the reducer groups retained submissions by local
slot, simulation cursor observed in Rust and active delay. It tries zeroing
each fixed-width sample, then splits rejected bit ranges into smaller ranges.
Every submission in a group changes together. Probes use the remaining shared
budget and require the same staged positions and delivery origins before
Godot runs. A retained input may change the bytes carried by its packet.
The packet's producer, send ordinal, route and kind must still match.

The minimized scenario is confirmed under the full gates —
twice per side in fresh processes with raw compression validation — before the
failure raises. The case's output directory keeps the minimized scenario,
the raw validation, per-repeat observations and a report with both diagnostics
and shrink statistics. If Godot completes with malformed observer output,
the report binds the raw logs. Both repeats must emit the same bytes and
parser diagnostic.

The two confirmation runs must reproduce the reduced diagnostic exactly.
This check is conservative for diagnostics that include packet contents.
Those contents can change during reduction, leaving some operations in the
replay. The stub-probe unit tests cover diagnostic stability, truncation,
delivery cascades, re-ranking, budget bounds, validity and convergence.

The `mesh_2_delays_2_0_raise` case also qualifies the reducer. The replay
retains both submissions of a stalled 32-byte sample at a two-frame delay and
reduces both to zero. Its companion schedule removes an incomplete local
step. The same delivery ID then refers to a later producer. The diagnostic
would still reproduce if the origin check were bypassed.
Four production controls run in a disposable copy of the addon. They change
repeat-last queue prediction, the exact prediction limit, standalone duplicate
ACK processing and confirmed bytes in a resimulation callback. Each saves
its changed source, original and reduced schedules, and both runtimes'
fresh observations. Stock Godot must also match the original and minimized
schedules.


## Runtime input-delay changes

A `delay` operation, `{"kind": "delay", "peer": p, "delay": d}`, calls upstream
`P2PSession::set_input_delay` and Godot `FortressPeerSession.set_input_delay`
for the peer's local slot. It has no `now_us`: Godot's API takes no clock, and
the source reuses the shared injected clock. The schema therefore requires the
operation to follow a step, poll or delay addressed to the same peer, so both
clocks agree. Godot stamps the raise's send with that peer's last step or poll
time and upstream with its live clock, so only send timestamps could differ:
retries and keepalives may fire one tick earlier in Godot. This is an accepted
timing difference, not a semantic one. It must also follow that peer's first step: upstream accepts any
fitting delay before the first input, while Godot's agreed config owns the
starting delay and returns `UNSUPPORTED`. Before-first-input changes are a
documented divergence, not compared.

Accepted raises and no-op repeats must report no error, no callbacks and an
unchanged frame. Refusals compare by outcome. Upstream
`InputDelayDecreaseUnsupported` maps to Godot `UNSUPPORTED`, and
`FrameDelayTooLarge` or `ConfigValueOutOfRange` map to `INVALID_CONFIGURATION`.
Validation recomputes every expected outcome independently. The bounds differ:
upstream accepts up to `127 - max_prediction`, while Godot's peer bound is
`(126 - 2 * max_prediction) / 2` for these 128-slot queues. The tighter Godot
bound is intended: every peer's queue must hold both delays, which upstream does
not enforce. With `max_prediction` 8 the band is 56–119 frames, about one to two
seconds at 60 Hz. Delays in that band
are rejected by all three schema validators. Values up to Godot's bound, and
from upstream's bound plus one through 1000, are compared. The confirmed-input
model adds each raise's gap frames, which repeat the latest scheduled sample.

Each accepted raise sends one input packet per remote in both programs, with
every pending frame and the raised connect-status frame. Gap frames do not add
a time-sync sample, matching upstream `enqueue_replicated_input`. Before this
gate, Godot sent one packet per added frame. Its intermediate packets announced
the final status frame before they carried it. Operation 1 of a two-peer raise
failed with `outgoing mismatch`.

Three cases cover lossy, rapid and stalled changes:

- `mesh_2_delay_change_loss` drops every third packet for four frames. It
  raises both peers repeatedly and includes refused decreases, a refused 500,
  and a repeated raise.
- `mesh_4_delay_change_rapid` starts at delay two with a reordered flight. It
  makes three consecutive raises, a raise to Godot's largest delay of 59, a
  refused decrease, a no-op and a refused 1000.
- `mesh_3_delay_change_stall` raises while stalled at the prediction window.
  It repeats the raise as a no-op, then makes later raises on other peers.

Mutation controls fail. If Godot ignores the operation, it stops at an
unobserved packet. If Godot drops refusal codes, validation fails at
`delay change outcome`. Per-frame gap packets fail with `outgoing mismatch`.

One upstream receiver behavior is excluded from the corpus. With a nonzero
initial delay `D`, a resend whose start frame is `D` arrives after frame `D`.
Upstream decodes it against frame `D - 1`, which the receiver never stored, so
it silently drops the packet. A raise before frame zero's flight is
acknowledged produces such a resend. Upstream ACKs only `D` until a later
retransmission, while Godot accepts the overlapping frames. The first
divergence is the ACK frame, then `confirmed_frame`. This is an ordinary
retransmission difference, not a delay-change rule: any resend from frame `D`
would show it. The rapid case therefore raises only after frame zero is
acknowledged.

## Asymmetric recovery across queue wrap

`mesh_3_asymmetric_recovery_wrap` runs three real upstream and Godot peers for
132 changing-input rounds, then one forward repair round. Receiver zero gets
player one's traffic promptly, while player two's traffic waits three rounds.
Each release delivers the latest accumulated input packet before its older
packets, exercising an actual multi-row recovery batch and stale overlaps.
The supported prediction window is eight; every peer must advance on all 133
attempts. The scenario explicitly disables checksum exchange through its
lifecycle settings. It does not change the source or production defaults.

Both runtimes must execute a LOAD at or beyond frame 128 and retain at least
129 independently reconstructed canonical confirmed boundaries per peer. The
witness tracks each sender's contiguous original rows at each receiving peer.
At every operation, it checks the reported confirmation against that frontier,
the preceding confirmation, and the prediction window. It compares each
delivered row with its original submission before counting it.

The controls alter confirmation during a late delivery, exceed the prediction
window, corrupt a delivered row, remove wrapped LOAD evidence, and corrupt a
corrected canonical boundary. Each control requires its declared diagnostic.
This evidence supports the simulated profile and oracle work in
[#34](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/34)
and [#59](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/59).
The capacity and lifecycle sections describe the other committed profiles.

### Rotating faults with shared endpoints

`mesh_<n>_mixed_fault_wrap` runs each layout for 152 rounds at window eight
and wraps the 128-row queue.

| Players | Slots per endpoint | Construction delays | Directed links |
| ---: | --- | --- | ---: |
| 2 | `[1,1]` | `[2,0]` | 2 |
| 3 | `[2,1]` | `[2,0]` | 2 |
| 4 | `[2,1,1]` | `[2,0,1]` | 6 |
| 5 | `[2,2,1]` | `[2,0,1]` | 6 |
| 6 | `[2,2,1,1]` | `[0,2,1,0]` | 12 |
| 7 | `[3,2,1,1]` | `[2,1,0,2]` | 12 |
| 8 | `[3,2,2,1]` | `[2,0,1,0]` | 12 |

Each slot's 32-byte input is BLAKE2s of the ASCII string `<round>:<slot>`
with decimal indices starting at zero. `mesh_8_mixed_fault_wrap_width_64`
repeats the eight-player layout with 64-byte BLAKE2b samples. The packet
row includes all local slots on the sending endpoint in slot order.

Every seven rounds starting at round eight, the schedule rotates to a
different directed link. It drops one input flight and holds the next two.
After the second held round, it delivers the newer flight, the older flight,
then the newer flight again. Every other input flight arrives in its emission
round. This schedule exercises 20 loss cycles in each case and covers every
directed link. The receipt identifies the dropped and first released packets,
their starting frames, the original row they both carry, and the exact release
operation. After release, the target must load its saved frame and immediately
advance it to the independently reconstructed state. Every endpoint must
confirm through that frame within six rounds of release.

The witness checks the contiguous receipt frontier on every operation. It
counts the agreed zero-padding prefix after the first stamped sample arrives.
At the next advance, it compares each newly confirmed frame's applied input
bytes against the original row and its state against independent replay. It
ignores the original prediction status once the actual bytes agree and
rejects later changes to the certified input or state. Each LOAD is checked
against its saved bytes. The full differential comparison checks every
callback against the actual source session.

Post-wrap controls corrupt the dropped row, the released row, and the saved
state. Other controls inflate confirmation before release, move the repair
LOAD after the advance, and suppress it altogether. The 64-byte case also
flips two input bits that cancel in the reference game's 32-bit fold.
It rejects the changed bytes when it first certifies the frame and when a
later correction tries to replace the same certified frame.
The [wrapped checksum case](#lifecycle-observations) covers lost mismatch events.

| Players and input width | Operations | Packets | Requests (Godot / Rust) | Largest packet row | Largest source compressed flight | Verified rows per endpoint |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| 2 and 32 bytes | 918 | 612 | 930 / 932 | 32 bytes | 133 bytes | 151, 152 |
| 3 and 32 bytes | 1,070 | 612 | 930 / 932 | 64 bytes | 262 bytes | 151, 152 |
| 4 and 32 bytes | 2,447 | 1,836 | 1,544 / 1,547 | 64 bytes | 263 bytes | 150, 151, 150 |
| 5 and 32 bytes | 2,599 | 1,836 | 1,544 / 1,547 | 64 bytes | 263 bytes | 150, 151, 150 |
| 6 and 32 bytes | 4,588 | 3,672 | 2,458 / 2,462 | 64 bytes | 263 bytes | 150, 150, 150, 150 |
| 7 and 32 bytes | 4,740 | 3,672 | 2,146 / 2,150 | 96 bytes | 393 bytes | 150, 150, 151, 150 |
| 8 and 32 bytes | 4,892 | 3,672 | 2,458 / 2,462 | 96 bytes | 393 bytes | 150, 150, 150, 150 |
| 8 and 64 bytes | 4,892 | 3,672 | 2,458 / 2,462 | 192 bytes | 786 bytes | 150, 150, 150, 150 |

The three-player case also exercises periodic checksum timing. Before the
fix, Godot emitted the solo endpoint's frame-60 report at operation 427,
using the confirmation advanced by the previous local sample. The pinned
Rust session checks its saved pre-submission frontier. Both engines now send
the frame-60 reports at operations 433 and 434 and frame 120 at 852 and 853.

The widest rotating-fault case uses encoded packets of up to 887 bytes in
Godot and 878 bytes with the source datagram codec.

The trace validator caps decompressed bytes at 4,096. The pinned runtime's
configured decoded limit is the row width times the pending-row budget, up
to its global decoded-byte cap. The wider case separately measures a
four-row receiver limit with three 64-byte slots per row.

| Payload | Source compressed bytes, accepted four rows | Source compressed bytes, refused five rows |
| --- | ---: | ---: |
| Per-slot BLAKE2b samples | 778 | 970 |
| Held inputs with zero padding | 48 | 60 |

The pinned source accepted 768 decoded bytes and refused the next full row
at 960 decoded bytes in both cases. Godot accepted an 859-byte encoded packet
and clipped the fifth pending row to the four-row budget. At an 858-byte
receiver limit it refused that same packet. Both runtimes kept confirmation
at `-1` after refusal and reached frame 3 on accepted original rows. The
lower-budget Godot receiver resumes with a fitting three-row packet. The
source resumes with the four-row packet. Both are compared against matching
runs without the refusal through the next prediction and through repair.
The ordinary mesh comparison uses the default transport budgets.

Run the launcher for each of the seven case names with both pinned Godot
editors. Each invocation runs the pinned Rust oracle and Godot twice and
requires equal results from the fresh processes.

```sh
python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" --case "$case" --output "$out"
jq '.cases[] | {name, operations, packets, godot_requests: .recovery_evidence.godot.requests,
    rust_requests: .recovery_evidence.source.requests,
    recovery_evidence, negative_controls, scenario_sha256, source_sha256, actual_sha256}' "$out/receipt.json"
sha256sum "$out/receipt.json"
```

The launcher saves the submitted schedule, both runtime traces and a bounded
shrink report on differential failure. Replay a saved schedule with the same
pinned source build and two fresh processes per runtime. Use a separate output
directory to keep the original artifact available for another replay.

```sh
python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" \
  --scenario "$out/$case-scenario.json" --output "$replay_out"
```

To reproduce a known disagreement, pass the exact first diagnostic from the
failure report. Add `--minimize` to reduce the schedule and verify the reduced
diagnostic twice. The receipt records the original artifact hash, both trace
hashes and the minimized report when requested. A changed diagnostic, a process
failure or a clean comparison when a disagreement is required fails the command.
An indexed diagnostic must still identify the original failing operation or
packet producer.

```sh
python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" \
  --scenario "$out/$case-scenario.json" --expect-divergence "$diagnostic" \
  --minimize --output "$minimized_out"
jq '.cases[0] | {outcome, diagnostic, minimized}' "$minimized_out/receipt.json"
```

A reproduced disagreement is recorded as `outcome: reproduced`. The receipt
qualifies the reproduction and keeps that outcome distinct from `matched`.
The new schedule is saved as `artifact-minimized-scenario.json`.

Use `--minimize-topology` in place of `--minimize` to try removing endpoints
or individual local slots before removing operations. Both passes share the
same probe budget. The report maps retained original slots, endpoints and
operations to the minimized schedule.

The reducer supports implicit single-slot rosters and explicit multi-local
layouts with at least two endpoints. It preserves per-endpoint starting
delays and any endpoint named by the lifecycle divergence policy.
It drops removed slots' submissions and preserves polls on surviving endpoints.
It drops deliveries on removed routes or from removed operations. Before
Godot runs, the pinned Rust observer must reproduce each retained delivery's
original producer, projected send position, route and message kind. A slot removal
can change when its endpoint sends, so a valid numeric delivery ID alone is
insufficient. The minimized diagnostic must survive both fresh replay pairs.

The ordinary corpus exercises a three-endpoint schedule, a multi-local
schedule and a rejected projection. The rejected projection keeps the
comparison diagnostic but shifts the delivery to another original producer.

## Seeded rotating faults

Generate a new rotating-loss schedule from a decimal unsigned 64-bit seed and
a player count from two through eight. The seed determines input bytes and the
order of the affected directed links. The schedule retains real packet IDs,
two rounds of withholding, release in reverse order and a duplicate delivery.
Every directed link is exercised, and affected rows must be confirmed within
six complete rounds after release.

```sh
python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" \
  --seed 7 --players 4 --output "$seed_out"
jq '.cases[0] | {generation, scenario_sha256, source_sha256, actual_sha256}' "$seed_out/receipt.json"
```

The launch writes the seed alongside the runtime receipts and saves the full
schedule as `mesh_4_mixed_fault_wrap-scenario.json` in this example. Use
`--scenario` to replay those exact operations later.

Nightly runs the [reviewed seed inventory](../scripts/oracle/nightly_p2p_seeds.json)
on both Godot pins. The inventory selects one generated workload per player
count from two through eight. The nightly seeds fit the exact JSON integer
range because the launcher receipt stores the seed as a number. Each workload
has an 11-minute limit. A failed workload leaves its logs and any generated
schedule in the artifact. The job saves the summary before preparing tools and
starting each workload. A separate step seals the retained files after the run,
including when the workflow stops the workload process.
The summary records the checkout, pin and generator digests, and the commands
to regenerate the inputs or replay a saved schedule. Verify the downloaded
`SHA256SUMS` against the digest in the job summary before checking its entries
with `sha256sum -c SHA256SUMS` from the unpacked artifact directory.

Run the same qualification locally from a clean checkout. Add `--players 4`
to run one workload or `--offline` to require the verified cached tools and
crates. Use a fresh output directory for each invocation.

```sh
python3 scripts/oracle/nightly_p2p.py --version 4.3 --output .cache/reference/results/nightly-p2p-4.3
```

### Hosted failure artifact control

Dispatch Nightly Axes with `p2p_failure_control=true` on the revision under
test. Each Godot pin runs the existing confirmed-prefix mutation in a disposable
project. The workload step must fail and both the seal and upload steps must
succeed. The expected first divergence is
`operation 4: submitted confirmed prefix frame 0 slot 0`.

Read the run's attempt and exact artifact IDs from GitHub. Download by ID and
verify the ZIP before extracting it. Set `repo` to the repository's owner and
name, `artifact_id` to one of the recorded IDs and `artifact` to a fresh local
directory. Run these commands with authenticated `gh`.

```sh
archive="$artifact.zip"
digest=$(gh api "repos/$repo/actions/artifacts/$artifact_id" --jq '.digest')
gh api "repos/$repo/actions/artifacts/$artifact_id/zip" > "$archive"
printf '%s  %s\n' "${digest#sha256:}" "$archive" | sha256sum --strict -c - &&
  unzip -q "$archive" -d "$artifact" &&
  (cd "$artifact" && sha256sum --strict -c SHA256SUMS)
```

Switch to the detached checkout named in the sealed summary and run its replay
commands. A reproduced control exits 1 with the exact diagnostic and
`control/failure-control.json`. Status 2 indicates a setup or verification
failure. Match the saved scenario, source trace and mutated observation digests
to the uploaded receipt. Then require the stock replay to match on both fresh
Rust and Godot runs.

## Non-power-of-two queue capacity

`mesh_3_capacity9_late_flight` is the first differential case with an explicit
`queue_capacity`: both adapters build their nine-row rings from the scenario
profile, and the strict contract validates the profile against the delayed-input
lead and against the peer session's own unclamped initial-delay bound, so a
profile production Godot refuses to configure is rejected at the contract seam
instead of failing inside an adapter. Runtime delay changes compare at the
capacity-aware bounds, modeled exactly as production computes them (truncating
integer division, no clamp): at capacity nine with prediction window four,
upstream accepts raises up to four while the Godot peer bound is zero, so the
only comparable change is one that both refuse (the witness raises to six;
upstream rejects the delayed-input span and Godot rejects any raise, and the
trace records the mapped `INVALID_CONFIGURATION`).

Three peers run forty-four rounds with one-microsecond protocol strides, so no
input retry timer fires mid-run; the mesh retry cases own retransmission timing.
From round six every packet from peer 2 to peer 0 is withheld while all other
routes keep flowing, so peer 0's slot-2 corrections stay pending through the
stretch. The released flight then forces one deep correction that re-runs the
withheld rows from a LOAD with every slot's actual input. Every peer must confirm
at least twenty-seven canonical boundaries — three full wraps of the nine-row
ring — with ordered requests, packets and states passing the complete existing
comparison twice per adapter. Controls remove the correction LOAD, hide the
pending predicted inputs and excuse the refused raise; each must fail at its
declared diagnostic. The case runs on both engine pins.

The case does not witness full-capacity occupancy. Public peer scheduling
cannot produce the receipt lead a full ring needs: every producer's frontier is
capped by its own prediction window over the shared confirmed frontier, so
mutual freezes bound any receiver's lead well below the ring size (the largest
contiguous confirmed resim span at the starved receiver here is three rows,
against a nine-row ring). Direct session receive paths do exercise
the retained floor and the refusal above it, and the session-level floor,
occupancy, physical-tag and recoverable-floor-input observations remain an
access-only SyncLayer oracle slice tracked in
[#61](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/61).

## Long ring-wrap flood

`mesh_2_wrap_flood`, `mesh_3_wrap_flood`, `mesh_4_wrap_flood`,
`mesh_5_wrap_flood`, `mesh_6_wrap_flood`, `mesh_7_wrap_flood` and
`mesh_8_wrap_flood` wrap real
queue rings under a withheld multi-round flood, and
`mesh_8_wrap_flood_32` keeps the full-fanout small-ring scale point. All of
them hold the explicit lifecycle profile with
desync detection off — the checksum lifecycle cases own that exchange — and
quality, keepalive, notify and disconnect bounds far above the schedule, and
protocol time still advances one microsecond per operation, so no timed traffic
fires and the flood is pure delivery scheduling. The committed schedules live
in `scripts/oracle/fixtures/wrap_flood` with digest provenance in their
manifest, so CI loads them instead of paying the builder's quadratic per-round
replays (`p2p_wrap_regenerate.py` owns deliberate regeneration); the launch
still verifies every gate against the current pinned binary, and a dedicated
wave launcher runs the wrap corpus beside the rest of the P2P family.

Every count two through eight holds the production default: the confirmed
frontiers climb past row 128 and the default 128-row queues wrap (each peer
confirms at least 129 canonical boundaries). The eight-peer full mesh emits
seven input packets and seven acknowledgements per peer per round, so the
default-capacity wrap there needs 16324 measured scheduled operations; the
deliberate raise of the oracle's scenario-operation bound to
20000 (a denial-of-service guard, not a corpus limit) admits it. The named
32-row eight-peer scale point stays as the fanout witness at the full mesh:
the frontier passes the whole reduced ring and climbs past it (at least 33
boundaries per peer), and the corpus keeps each per-case capacity in its
committed profile. `mesh_4_wrap_flood_window_8` runs the same four-peer flood
at the deepest supported prediction window, so the wrap axis is pinned at both
the family window four and the boundary window eight; its deeper stall cap
(`frontier + 8`) heals through a deeper LOAD correction (measured seven rows)
with every later frontier still compared exactly. The two delay profiles carry
heterogeneous per-peer construction schedules through the same flood:
`mesh_3_wrap_flood_delays_2_1_0` holds the delay band's three distinct
extremes across a three-peer mesh and `mesh_4_wrap_flood_delays_2_0`
interleaves the extremes across four peers, so each machine wraps its ring
while its delayed early samples stay stamped, compared and confirmed
end to end. `mesh_4_wrap_flood_capacity_9` is the family's non-power-of-two
scale point: the same full-fanout four-peer flood on the nine-row ring of the
capacity profile (524 measured scheduled operations), so the healed frontier
passes the whole reduced ring and climbs several rows past it (measured 16
boundaries per peer, six silent stalls each, one three-row LOAD heal) — the
total-silence complement of the partial-outage `mesh_3_capacity9_late_flight`
case on the same ring. `mesh_4_wrap_flood_width_32` carries the input-width
axis through the same flood: four solo machines wrap the default 128-row ring
on wide 32-byte rows (3828 measured scheduled operations, 3266 packets), so
every wrapped flight row, XOR-delta reference and confirmed fold runs at the
compared maximum width — the width analogue of `mesh_4_width_32`, which owns
ordinary width delivery without a ring wrap. Each machine measured 134
predicted advances, six silent stalls, one three-row LOAD heal and 134
confirmed boundaries past the ring, with the row-shape controls proving the
comparison reads the wide tail bytes. `mesh_4_wrap_flood_width_1` holds the
same flood at the compared minimum width, so the smallest supported row wraps
the same default ring through the same freeze and heal (identical 3828
operations and 3266 packets — the width changes the payload bytes, not the
schedule — with 134 predicted advances, six silent stalls, one three-row LOAD
heal and 134 confirmed boundaries per machine).
`mesh_4_wrap_flood_couch_2x2` carries the local-slot
layout axis through the same flood: two couch machines each own two local
slots, so every confirmed row folds two local samples per machine and the
withheld burst releases both machines' shared-address flights through one deep
LOAD heal (137 confirmed boundaries per machine, seven silent stalls each,
four heal rows). This fixture uses the default lifecycle settings. The
quality, keepalive, notify and timeout timers stay inert. The upstream default
`DesyncDetection::On { interval: 60 }` keeps checksum reports in the packet
comparison past frame 60. If a scenario explicitly sets `checksum_interval`
to zero, the validator rejects a checksum report.
`mesh_4_wrap_flood_split_2x1x1` holds the three-machine split: one machine
owns two local slots beside two solo machines, so records and evidence address
three machines while four slots step (2213 operations, 1646 packets; 134
confirmed boundaries per machine through a three-row heal, with the couch
machine's covered-row refusals measured at eleven silent stalls beside the
solo machines' six). `mesh_4_wrap_flood_couch_3x1` holds the asymmetric
two-machine shape: one couch machine owns three local slots beside one solo
machine, so the largest compared flight row carries three slots' inputs in one
packet (1128 operations, 558 packets; 137 confirmed boundaries per machine
through the four-row heal).

A multi-slot machine advances on the first step that submits a covered row —
the staged row stays covered across refused advances, so after the release
un-caps the frontier that is the group's first slot and the machine's later
slots land on the already advanced frame. Deriving their bytes from a
per-round model submitted one machine frame under two different byte rows
(the trace contract's changing-stalled-sample refusal, first hit by the
three-machine split's build), so layout builds observe the trace after every
slot step and each payload follows the machine's own current frame; the
committed solo schedules are rebuilt byte-identically by the corrected
builder, and the couch case's dynamics (boundaries, stalls, heal depth) are
unchanged — only its second-slot payloads moved onto their real frame.

From round eight every packet — inputs and acknowledgements alike — is
withheld from every link for six consecutive rounds. The missing
acknowledgements freeze each confirmed frontier, so each machine advances only
until it hits the shared prediction limit (`frontier + window`) and then stalls
silently: the raw source trace leaves the refused advance unnamed, Godot names
it `PREDICTION_STALL`, and the shared normalization maps the silent
frame-frozen steps to the same diagnostic on both sides. The release is the
flood: the whole withheld burst arrives back-to-back in reversed order with the
two newest withheld input packets re-delivered behind it as duplicates, so the
heal runs through one deep LOAD correction that re-runs the starved stretch
with every slot's actual input, and normal confirmation resumes afterwards.

The builder derives each step's payload from the machine's observed frame —
a stalled step reschedules its current frame, so repeated stalled samples stay
byte-identical — and re-verifies that model against every observation, so a
wrong model fails the build instead of shipping an inconsistent schedule. The
receipt requires, per side: a release run — the deliver run ending at the last
duplicated re-delivery — of at least the withheld stretch's own input share
(one input flight per peer for every withheld round but the first), the
duplicated deliveries themselves, predicted advances and silent stalls through
the starved stretch (at least one per machine), a correction of at least three
rows from one LOAD, and every peer's confirmed boundary count past its ring's
capacity. Controls clamp every confirmed frontier below the capacity, remove
the correction LOADs, rename the stall diagnostics while advancing their
frames and hide one machine's predictions or stalls while every aggregate
count stays large; each must fail at its declared diagnostic. Every case runs
on both engine pins, twice per side, with the raw compression validator over
the whole trace. The two-peer raw trace stays inside the tooling's stdin
bound; the larger default-capacity raw traces exceed the old four-megabyte
guard, which is now thirty-two megabytes in the oracle binary and its
standalone Python validator — a denial-of-service guard, not a corpus limit.

## Lifecycle observations

Eleven two-peer lifecycle scenarios compare real quality reports, echoed replies,
keepalives, interruption and resume events, timeout, pacing recommendations,
and checksum exchange. Timer cases exercise interval equality and interval plus
one. Delayed quality replies produce actual RTT observations. One case combines
100 ms RTT with retained input to compare the source frame estimate at 60 FPS.
The skew case produces an actual `WaitRecommendation`, including its skip count.
Matching and reordered input cases exchange nonzero checksum inventories without
false desync events. The divergent initial state produces an actual source
`DesyncDetected` with frame, peer and both checksums.

The `checksums_diverge_wrapped` case starts with divergent state and holds
one direction's traffic for two turns out of every three through frame 179.
The receiver loads corrected state after frame 128. Both peers publish
checksums for frame 180 after prompt delivery resumes. Only peer one's
frame-180 report is delivered. The next step reports its mismatch against
peer zero's previously published checksum. A control removes the event and
its associated close notifications and packets. The comparator rejects the
missing terminal trigger.

The same case also runs three controls through disposable copies of the
Godot addon. Reproduce them on each pinned editor with
`python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" --case checksums_diverge_wrapped --output "$out"`.
The full unmodified schedule matches pinned Rust in two fresh processes per
runtime. Each altered schedule runs twice and keeps all earlier records and
packets identical to the original Godot trace. Truncating at the failed step
preserves the original packet IDs without requiring later packets that the
altered session may never send.

| Control | Failed operation | Causal packet |
| --- | ---: | --- |
| Skip the frame-128 repair LOAD on peer 1 | 775 | Input 514, created at 762 and received at 768 |
| Publish peer 0's frame-129 confirmation early | 777 | Input 521, created at 775 and received at 782 |
| Suppress peer 0's frame-180 mismatch event | 1099 | Checksum 734, created at 1093 and received at 1098 |

The skipped LOAD causes the game to refuse the next callback at the wrong
frame. The confirmation control changes only the published frontier on the
last recorded operation. The mismatch control retains the terminal code and
close notifications while dropping the comparison event. The oracle saves the
original trace, each control's schedule and addon diff, both fresh observations,
and the SHA-256 inventory under `control-wrapped-gameplay/`.

The one-way partition case first confirms three frames in both directions and
then silently drops every packet from peer 0 while delivering all of peer 1's.
The starved peer predicts through the missing inputs and latches its own
`network_interrupted` during the starvation rounds, once nothing has arrived
past the shared notify bound. The tail polls then advance the clock without
delivering more packets, so the fed peer — whose last packet arrived during the
starvation rounds — latches its own interruption at the first tail poll, and
the starved peer's terminal fires at exactly the timeout bound at the final
poll. Neither side observes a departure other than the single final terminal.
The comparison requires both peers' frames, stalls and canonical states to
match through the last shared operation, including the fed peer's prediction
past its last received input.

The partition-heal case keeps the same one-way starvation inside the disconnect
timeout instead of ending at a terminal. Peer 1 latches its interruption, keeps
predicting through six withheld rounds, and the entire withheld burst then
arrives at once: `network_resumed` fires on the first recovered packet and the
recovered inputs force a deep LOAD correction through the public advance API.
The schedule then re-delivers the first withheld report on purpose, so peer 1
answers the same echoed token twice and peer 0 re-measures that duplicate
against its current clock exactly as the pinned oracle does. Three more
confirmed rounds follow, and the schedule ends synchronized with no terminal on
either side. The tail polls sit past the notify bound, so both peers latch a
second interruption there — recorded but never terminal, with most of the
timeout still ahead. The named evidence requires the interruptions, the resume,
the recovery LOADs and one per-sender duplicate echo; controls mutate the
notify payload and remove the resume event.

The three-player partition-heal case extends the same bounded starvation to a
mesh. All three links confirm a real prefix together, then the direct 1<->2
link dies in both directions while both cut peers keep their links to peer 0.
Each cut endpoint latches its own remote-attributed `network_interrupted` past
the shared notify bound — the attributed event peer is the departed remote,
not the observer, and the builder requires both attributed latches — and both
cut peers predict through six withheld rounds on their surviving links. The
withheld burst then arrives inside the disconnect timeout: both cut endpoints
observe `network_resumed`, the missing inputs force deep LOAD corrections
through the actual public advance API, and three more confirmed rounds end the
schedule synchronized with no terminal on any peer. Peer 0 observes no
interruption while the cut lasts, though its own idle tail polls latch
interruptions once traffic stops. The named evidence requires both attributed
interruptions, both resumes and the recovery LOADs; controls mutate the
notify payload, remove a resume event and invent a self-interruption by
retargeting an attributed event peer.

The partition-fairness case rotates one bounded starvation through every link
of the three-player mesh, so the schedule stays long-lived and no link or peer
receives different treatment. A three-round prefix confirms all three links
before the first turn, and each turn withholds one link in both directions
for six rounds: both cut endpoints latch their own remote-attributed
`network_interrupted`
past the shared notify bound — the builder requires both attributed latches
per rotation — while the third peer keeps both of its links alive. The
withheld burst then arrives inside the disconnect timeout: exactly the two
cut endpoints observe `network_resumed`, and the missing inputs force deep
LOAD corrections through the actual public advance API. Three confirmed
rounds re-synchronize the mesh, so every later turn opens on links that all
just confirmed, and after all three links have starved exactly once the tail
rounds and polls end the schedule synchronized with no terminal on any peer.
The builder requires both attributed latches and exactly two resumes per
rotation, and requires no further resume through the tail; the named evidence
requires the interruptions, the resumes and the recovery LOADs. Controls
mutate the notify payload, remove a resume event and retarget an
attributed event peer into a self-interruption.

The `partition_heal_wrap_couch` case distributes eight players across four
endpoints with local slot counts `[3,2,2,1]` and delays `[2,0,1,0]`.
It confirms original rows through the 128-row queue wrap before holding
traffic on one bidirectional link. Other links continue to deliver. The
witness requires both interrupted endpoints to attribute the event to the
remote endpoint and resume before the deadline. Released rows must trigger
a LOAD of the earliest corrected frame. Every endpoint must confirm the
affected prefix within six rounds of release. The receipt records both
directions' input arrivals, interruptions, resumes, repairs and verified
canonical rows.
[#576](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/576)

```sh
python3 scripts/oracle/p2p_launch.py --offline --godot "$editor" --case partition_heal_wrap_couch --output "$out"
jq '.cases[0] | {operations, packets, lifecycle_evidence}' "$out/receipt.json"
sha256sum "$out/receipt.json"
```

The schedule compares 4,552 operations and 3,416 packet deliveries. The four
endpoints confirm frame 129 before the cut and frame 139 within six rounds
after release. Each cut direction holds six flights. The first changed rows
land at operations 4336 and 4337 and cause LOADs of frames 132 and 133.
The runtime may report input confirmation on delivery before its next
simulation step replays the corrected rows. The receipt records both
frontiers. The witness rejects a missing resume, a shifted LOAD target,
equal noncanonical SAVE and LOAD bytes, and confirmation while the original
row is still withheld.

The companion `partition_heal_wrap_2` through `partition_heal_wrap_7` cases use
the same four-round cut and six-round recovery gate. Endpoint numbers are
zero-based. Endpoint delays apply to all local slots on that endpoint.
The last affected frame uses the larger delay of the two cut senders.

| Players | Slots by endpoint | Delays by endpoint | Link cut in both directions |
| --- | --- | --- | --- |
| 2 | 1, 1 | 2, 0 | 0 and 1 |
| 3 | 2, 1 | 0, 2 | 0 and 1 |
| 4 | 2, 1, 1 | 1, 2, 0 | 0 and 2 |
| 5 | 2, 2, 1 | 0, 1, 2 | 1 and 2 |
| 6 | 2, 2, 1, 1 | 2, 0, 1, 0 | 0 and 3 |
| 7 | 2, 2, 2, 1 | 0, 2, 1, 0 | 0 and 2 |

The receipt records the actual held packet IDs and the first full recovery round
where every endpoint confirms the affected prefix from canonical callbacks.
Each healthy direction must deliver its newly stamped row in every cut round.
A four-player control repeats an older row on a healthy link and delays the
missing new row to the next round. The witness must report the missed round.
The two-endpoint cases have no healthy directions during the cut.
[#579](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/579)

Source observations call public `network_stats()` and `frames_ahead()`.
`network_stats()` returns `NotSynchronized` before one whole elapsed second.
Traces retain that error instead of substituting inferred zero gauges.
Available RTT and local/remote frame advantage gauges remain compared.
Godot observations preserve the source API's subsecond availability rule;
Godot's own gauges are available earlier through its production API.
The source caches pacing before submitting the next local input.
Checksum send and comparison use confirmation published by the previous advance,
not a receipt floor that increased during delivery. Comparisons require a frame
strictly below that published floor. Actual callback snapshots supply checksums.

Raw source messages retain unsigned 128-bit checksum and timestamp integers.
The development Rust adapter enables JSON arbitrary precision to preserve them.
Python validates each raw integer independently before semantic comparison.
Positive raw-message probes require exact ping/pong values above 64 bits,
including the maximum unsigned-128 value, through the actual source decoder.
Separate rejection controls cover boolean, float, string, null and range aliases.
Godot decodes actual production bytes, including tokens and checksum payloads.
Standalone malformed nested settings, including a present null lifecycle object,
fail in both real executables. Omission retains the P3 profile.
Persistent controls alter events, peer/frame/checksum payloads, metrics and
terminal boundaries. Each control declares its intended diagnostic and selected
operation or packet before execution. The unfrozen terminal control preserves
valid canonical callback/state evidence so rejection must reach the frozen-policy
guard. The eight named acceptance cases require nonzero actual source
observations and their specified controls before publishing success; arbitrary
short custom profiles remain valid inputs. Receipts retain these counts.
The standalone `--corpus-case` option requires a recognized name, an expected
source trace and a lifecycle-enabled scenario. Omit it for custom input profiles.
Additional observer controls encode mutated ping, pong and
checksum bytes, decode them, and require rejection at the selected packet.

Godot fixed membership terminates on a timeout or detected desync.
The source can continue callbacks and input submission after reporting desync.
A narrow comparison projection permits only the first terminal event at the
final submitted operation. It requires the exact trigger payload, peer and
pre-operation canonical state. Godot must preserve that frame and state without
callbacks. Raw source callbacks, subsequent state and outgoing input remain in
the artifact; the comparison excludes only this final source continuation.
Godot's terminal `GOODBYE` packets use reason 255. Their exact encoded observations
and local link-close extension events remain recorded. Only the final real desync
policy permits them: exactly three consecutive GOODBYEs for each owned remote,
and exactly one ordered close event per remote. Self events, duplicates, missing
notifications and timeout notifications fail validation. The projection excludes
only that validated final terminal suffix. Postterminal gauges remain raw observations,
with no cross-policy parity claim. Extra earlier triggers or later submitted
operations invalidate the projection. Runtime tests separately verify frozen
postterminal API calls and bounded terminal notification.

A source-only zero-window checksum audit advances without SAVE requests or
checksum reports.
Godot captures additional zero-window SAVE callbacks to provide usable checksums;
that stronger runtime behavior is an explicit extension outside this comparison.
Unknown or stale pong hardening, hostile peer policies, bounded diagnostic
ownership and full release matrices have separate runtime coverage.

## Evidence

The output directory retains submitted scenarios, raw source observations,
Godot observations, each repeat's process logs, control artifacts and a receipt.
The receipt records source/tool/manifest/engine/binary hashes, upstream revision,
verified archive identity, upstream Rust tree/manifest/lock hashes, Cargo and
Rust versions, Git commit/dirty state and ordered case inventories. Source
inventory or content changes during execution invalidate the attempt. The
upstream inventory includes every Rust file plus its manifest and lock; it is
checked after compilation and before publication. Engine identity is captured
before its version probe, and Rust binary identity immediately after compilation;
paths, bytes and executable modes are rechecked before execution and publication.
Receipts retain these captured identities rather than hashing replacement tools
after they have executed. Isolated drift controls never modify trusted caches. A prior
success receipt is removed before any replacement execution, including a failed
engine probe.

This gate proves the scoped fake-transport gameplay path. It does not establish
WebRTC delivery, browser deployment, cross-platform release parity, spectator
sessions, replay format, hot join or broad release timing/fault coverage.


## Scoped coordinated-drop history comparison

Run the actual pinned source and production Godot witness with:

```sh
python3 scripts/oracle/drop_history_launch.py --godot godot
```

Both pinned engines run this gate in the existing oracle CI leg. The launcher
executes one-row and four-row single-target cases plus four-row two-target cases,
each with clean and lost-first-backfill delivery, twice in fresh processes. Five additional grouped four-row cases use unequal exposed confirmation,
including first-COMMIT loss alone and combined with first-backfill loss, and a case that loses the coordinator's first prepare. Two further unequal grouped cases lose the first follower ACK, alone and after both earlier losses. It records the pinned
archive, complete upstream source inventory, local sources and project settings,
resolved pinned cargo/rustc identities, engine/oracle identities and comparison bytes. Sources and executables must remain unchanged
until the receipt commits.

To qualify the registered version-6 source before a pin upgrade, select its
exact revision:

```sh
python3 scripts/oracle/drop_history_launch.py --godot godot \
    --source-revision 25e8020d1a5fd40c4f16b37f97b5ec5329a8566d
```

The launcher verifies the candidate archive and lockfile, then builds its
observer in an isolated Cargo target. The version-6 comparison checks the
participant digest, terminal epoch, original donor and history range, and
terminal abort. The cut announcement carries an empty receipt inventory.
The comparison requires that announcement before the first donor backfill.
Forwarded backfill preserves its original donor. The observer records each
checksum report's addressed recipient. The report header binds the sender's
seeded connection, which both outgoing routes share. Interval-one reports
retain all 64 basis bits and exercise both survivor directions before and
after the agreed freeze floor.

Three endpoints first play six frames with changing four-byte samples.
Each endpoint owns one slot in the single-target cases and two in the grouped cases. The departing
peer then submits frames six through eight or eleven. One real recipient link withholds
frames starting at eight from survivor zero; survivor one retains the complete suffix. Both survivors expose
confirmation four while their actual target receipts differ at seven/eight or seven/eleven.
Every grouped target has its own observed retained interval and original changing inputs.
The unequal-exposure pair also advances only coordinator zero once through its real
request API. Its new original input reaches survivor one, producing public confirmed
frontiers four and five without editing an inventory or session counter. The actual
source inventories retain floors three and two. Each process must report those exact
frontiers and inventory payloads; replacing either higher exposed frontier with four
fails an independent negative control. Coordinator zero reaches frame twenty-three
while survivor one reaches twenty-two, preserving the same twenty original canonical
prefixes. Clean, lost-first-history, lost-first-COMMIT and combined-loss cases exercise this schedule.
The source then explicitly removes the target. Godot detects its elapsed timeout.

Two additional cases play 251 warmup frames before that six-frame setup. Both
128-row queues have processed 257 original frames before the unequal suffix begins.
The departing target's original frame-zero tag is physically overwritten in Godot;
the source's public confirmed-row API also rejects that expired row before removal.
Neither test alters inventory bytes or private counters to create that condition.
Clean and combined INVENTORY/history/COMMIT/ACK-loss runs then recover original
rows 259–262, commit cut 262 for both targets, and compare twenty canonical
boundaries beginning at 251. The independent game computes every preceding input
from frame zero, preserving accumulated state and absolute frames rather than
normalizing the wrapped trace into the short scenario. Exact source/Godot retained
starts, original encoded ranges, retry identities and statuses remain checked.
Mutation controls reject skipped warmup and fabricated eviction evidence, as well
as changed post-wrap rows, canonical bytes and donor packets. The global floor
still protects the required donor suffix; these cases do not establish physical
no-donor eviction, actual browser missing-history recovery or complete barrier parity.

Each implementation must transfer every original missing row from donor one to
coordinator zero, commit cut eight or eleven, and continue to frame twenty-two. The loss
scenario discards the first actual historical backfill packet before socket delivery.
Both implementations must resend its exact original range, operation identity and
bytes, and the recipient must receive that retry. The clean scenario remains a
paired control with identical canonical input history. The lost-COMMIT cases discard the coordinator's first
irreversible COMMIT before socket delivery. Each runtime must deliver a later exact retry,
freeze both target slots at eleven and preserve every original canonical prefix. Combined
loss separately withholds the first donor packet before dropping the first COMMIT.
Source and Godot trace version 6 retain separate loss banks and prepare/inventory/COMMIT/ACK emissions/receipts.
ACK loss selects the follower's own COMMITTED participant report; the pinned source can forward other participants' certificates.
The source must resend the same follower certificate through its retained journal. Godot must receive an exact COMMIT retry after the lost ACK,
then deliver the same ACK bytes. Its global observed control order distinguishes those operations from an invented early response.
Both ACK cases preserve the same twenty original canonical boundaries. Missing retry receipts, fabricated loss on a clean trace,
restored discarded ACKs and ACK receipt before the repeated COMMIT all fail independent controls;
the parser reconstructs the complete certified Godot ACK independently.
Two further unequal grouped cases omit the follower's first actual INVENTORY answer,
alone and combined with first-history/COMMIT/ACK loss. Each runtime must deliver a later exact
retry of that same participant's original retained intervals. The Godot parser independently reconstructs
the complete encoded inventory, including the participant/session identity, exposed frontier, ordered
target eras and every original interval. Emission identities reconcile discarded versus delivered answers;
the received retry must precede COMMIT. Relabeling a clean trace as answer loss, removing either
runtime's retries or changing the Godot inventory bytes fails the corresponding exact diagnostic.
The source socket shares one bounded observation counter across all endpoints. It records control
emission inside `send_to` and receipt inside `receive_all_messages`, independently of later outbox
routing and recipient-grouped result collection. The parser checks order domains, global uniqueness,
per-participant order and receipt after its actual emission, then requires inventory consumption
before the first COMMIT emission. Controls separately move inventory emissions and only their
consumption after COMMIT; unchanged payloads and delivery identities cannot conceal either error.
The Godot fixture also separates accepted production publication from receive entry. A test-only drop subclass observes exact packets newly appended by the synchronous production send; per-packet
FIFO observations survive later routing and deliberate loss. Every production barrier payload, including the donor plan sent straight to an endpoint, reaches its recipient through one publication seam, so a prepare, inventory, COMMIT or acknowledgement published but never routed fails the fixture's own completeness assertion rather than a
Python comparison; a controlled unrouted-prepare mutant fails exactly that assertion and survives when prepare publications are not recorded. A separate first-prepare loss scenario drops the coordinator's first routed proposal and reconciles its emission, receipt and byte-identical retry like the other control losses. Receive order is captured before calling
`peer.receive`, so a COMMIT published inside that call follows input handoff. Only successful receives
are retained. Inventory, COMMIT, acknowledgement and prepare action orders share one bounded counter whose every draw is guarded in the fixture; duplicate orders,
receipt before publication and COMMIT before inventory consumption each fail explicit controls.
Both cases preserve all twenty independent canonical boundaries, finalized inputs and statuses.
For COMMIT loss,
the parser reconstructs the complete certified Godot COMMIT independently.
Delivered discarded COMMITs, missing loss evidence and changed encoded cuts must fail.
The four-row case also changes actual
encoded interior donor bytes before delivery. Swapping two interior bytes preserves both
endpoint rows, every player's final accumulator and the final canonical state; the independent prefix comparison
must still reject the altered intermediate history.

The source trace records actual DropBackfill emission and socket receipt. Every
source control must carry the expected typed operation: coordinator zero,
generation zero and sequence one, with an independently calculated FNV-1a
digest of every ordered target slot and generation. The parser separately checks
actual PREPARE target generations and participant lists, every inventory receipt,
phase-specific certificate fields and independently reconstructed commit digests.
A matching operation digest cannot substitute for those payload fields.
Malformed or foreign backfill operations
cannot pass through matching emission and receipt copies. Each
control emission has an identity carried through the actual incoming socket queue.
The Godot trace records encoded history-packet emission and successful receipt;
both traces reconcile exact receipt multiplicity and order against emissions minus
the discarded first emission, and require a later retry. Relabeling a clean trace
as loss, delivering the discarded emission, or reordering source receipts must fail.
An independent
parser checks its identity, range and original payload. Godot operation and target
eras come independently from the fixture's fixed connection IDs; its sequence and
bounded target digest must match that constructed identity. The grouped case checks
both target freeze cuts, both target generations and both retained inventories;
removing or changing only the second target must fail. Both survivors export
twenty finalized input-byte rows. Their corrected canonical game states, original
input bytes and actual ADVANCE callback statuses must match an independent
Python reconstruction. Godot finalized-export statuses are checked separately;
NONE, PREDICTED or unknown numeric values cannot be normalized into CONFIRMED. Trace mutations remove donor emission/receipt or corrupt
the cut, original input, state, status and encoded packet. Loss controls remove the
dropped packet or source retry evidence, or change the recorded lost Godot packet; each must fail its
specific validation gate. Three additional process controls perturb an owned Godot
export to NONE/PREDICTED/unknown status 42 at the observation boundary and require the exact status
refusal, without changing game state or application callback records.

The pending-decision deadline check runs on both Godot pins and the pinned
Rust source. Godot holds the coordinator's encoded COMMIT from an already
certified follower. Rust can apply a decision after collecting every READY,
and a forwarded COMMITTED report can supply the same decision. The Rust
socket therefore also holds the coordinator's READY and COMMITTED
reports to the follower. It releases the original READY and COMMIT in one
receive batch at offsets −1, 0 and +1 µs from the 2-second deadline. The clock
starts at the public removal request after six warmup and three target-only
turns. Only the early case reports the target's drop and cut, then applies
the returned gameplay requests to advance the game. At
equality and after, Rust emits a timeout ABORT for the same operation and
its next advance returns `NotSynchronized` without changing the game frame.
All three runs preserve the exposed original input row at frame 4 after
the advancement attempt. Godot's
own configured deadline likewise refuses the COMMIT at equality and after.

The all-donor-loss comparison begins at unequal confirmed frontiers of four
and five with two departing slots. Godot applies pending corrections and
routes the recovery traffic before the barrier opens. The coordinator's
confirmation then reaches five, so both Godot survivors expose through five
before the barrier and the pinned source retains the unequal opening.
Both transports discard every original history packet for
rows 8–11 after the proposal and inventory receipts. The Godot observer
binds each routed copy to its accepted publication and checks the 50 ms
retry intervals. The pinned source records each send on the protocol clock
and emits a timeout ABORT from each survivor. Its next advance returns
`NotSynchronized`, both target handles stay connected, and the original
retained confirmed rows match before and after expiry. Godot reports
`timeout` when the donor reaches its deadline and the coordinator receives
the donor's ABORT in the same tick. The coordinator's event drains one tick
later. Neither survivor advances or freezes either target. It checks every original confirmed row, status and canonical game
prefix through frame five on each survivor. Both runtimes preserve the recipient's
target receipts at 7 and the donor's at 11. The paired Godot control applies
the same pending corrections and exposes the same rows before the barrier,
then delivers the original donor packet, freezes both slots at 11 and
continues through twenty canonical prefixes. The retained donor rows remain resident in both runtimes.

This establishes single-target and grouped two-target missing-history donor scenarios
with clean delivery, one lost original historical backfill, and unequal grouped inventory/COMMIT/ACK loss alone or combined. The two implementations
use distinct wire formats and different departure triggers. Their retained
history floors also differ before the drop. This gate does not establish wire
interoperability, complete barrier participant/sequence/journal parity, all
asymmetric exposed-frontier cases beyond the four/five schedule or the remaining negative
history paths. In the coordinated v6 source, the confirmation fold includes the running
recipient's contiguous target receipt and the prediction gate bounds the input-ring reclaim
floor. A recipient that never received frame F therefore keeps an eligible donor from
evicting that row while the recipient remains in the fold and the target remains active.
See the pinned [confirmation fold](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L15532-L15568)
and [ring reclamation](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1647-L1675).
The wrap schedules exercise recovery after old slots are reused. The Godot
[minimum-capacity witness](peer-lifecycle.md#unequal-confirmation-frontiers)
checks a physical tag directly. The retention argument applies while the
recipient remains in the confirmation fold and the target remains active.
The [live browser witnesses](peer-lifecycle.md#unequal-confirmation-frontiers)
exercise recovery and its refusal paths. The release prerequisites stay in
[#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48).

### Selected history donor leaves

The v6 drop-history launcher also compares a four-endpoint schedule. Rust
opens target removal through its public API. Godot delivers the target's
Goodbye. Only the selected non-coordinator donor has the missing original
frame 8, and the observer keeps its first addressed chunk for each recipient.

The Rust delivery control and the control that holds the chunk for 300 ms
with the donor still active both certify cut 8. Both original chunks reach
the addressed sockets before the coordinator broadcasts COMMIT. The recipients
install the missing row and report the target dropped before gameplay advances.
The remote recipient's socket reads the coordinator's original COMMIT before
its first installed sample. The source confirmation accessor temporarily
reports frame 3 at installation and returns to 5 before advancement. The
source documents this non-monotonic accessor.
All three survivors then match canonical inputs, disconnected status and
state through frame 16.
When the donor instead goes silent after the first chunk publication, the
two recipients enter `Synchronizing` on the 220 ms sampled tick. Their current
frame remains 6 and confirmation remains at 4. The source publishes no COMMIT
or ABORT. Both slots stay connected in the logical roster without a certified
removal.

The source's automatic admission still counts the four-endpoint epoch while
the two other links are silent, so the remaining pair cannot form a strict
majority. Its cleanup closes the pending operation.
[Pinned admission](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16647-L16658)
and [cleanup](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L5564-L5587).

Both original chunks reach their sockets at 426 ms on the source clock,
after release at 425 ms and both terminal samples. The original rows stay
intact, and both advancement calls return `NotSynchronized`.

In the Godot fixture, the donor's Goodbye ends the two pending operations
with `participant_lost` at the Goodbye tick. The receipt records the
original replay rows, the unchanged snapshots, and the actual refusal codes
for late delivery and gameplay. Its delivery control certifies cut 8 and
checks all three canonical histories through frame 19. The clock origins,
departure triggers, wire formats and terminal signals belong to their
respective runtimes. The Rust timing is a bound for this sampled schedule.
The exported [three-player SignalFish witness](peer-lifecycle.md#unequal-confirmation-frontiers)
checks the room restart when the selected donor's browser closes.

### Donor retention at the live-recipient bound

The four-endpoint witness for [#559](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/559) keeps the target and both
recipients active while withholding original target inputs to recipients 0 and
2 starting at frame 8. The three surviving sessions use 18-row rings with an
eight-frame prediction window and zero input delay. The recipients expose
original frames 0–7 and still lack frame 8.

For a remote target slot, Godot folds every live endpoint's contiguous receipt.
A missing frame F limits a donor's confirmation to F−1. Prediction then bounds
its current frame by F−1 plus the prediction window, so its rollback floor
cannot pass the missing row. If an append reclaims the floor row's ring slot,
the queue keeps its original bytes in separate storage. The same mechanism is
present in the pinned source's [confirmation fold](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L15532-L15568),
[prediction gate](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6759-L6774),
[rollback floor](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/mod.rs#L400-L408)
and [full-ring append](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1647-L1675).

With zero delay, a recipient can stage a last input at its stalled current
frame, 15. As the target includes its receipt for that slot, target confirmation
is at most 15 and the target can stage frame 23 at its own prediction stall.
Godot reaches both bounds. The donor's real frame-23 input replaces tag 5
and its frame-8 tag still contains `6d6e6f70`. Both recipient rings retain tag 5
and have empty frame-8 slots. The receipt records both tags before and after
for each survivor. Frame 26 would be required to reuse the donor's frame-8 slot. The pinned Rust schedule stops the target at current 22 and
confirmation 14. Its donor's retained interval moves from [4, 7] to [6, 22],
which spans frame 8. The source receipt derives its reclaim floor from the
observed current frame and configured window, while Godot reads the floor
and the ring tags directly.

| Runtime | Eligible survivor | Target receipt | Confirmation | Rollback floor | Frame 8 |
| --- | --- | ---: | ---: | ---: | --- |
| Godot 4.3 and 4.7.2 | Recipients 0 and 2 | 7 | 7 | 7 | Tag empty |
| Godot 4.3 and 4.7.2 | Donor 1 | 23 | 7 | 7 | Tag 8 |
| Pinned Rust | Recipients 0 and 2 | 7 | 6 | 6 | Outside retained [5, 7] |
| Pinned Rust | Donor 1 | 22 | 7 | 7 | Inside retained [6, 22] |

Both Godot outcomes use the same input and delivery schedule up to the
donor's addressed history publication. Delivering it installs all original
frames 8–23, certifies cut 23 and keeps three survivors in canonical agreement
through frame 28. Delivering the donor's Goodbye first excludes the only holder.
The departed donor still owns frame 8. Neither recipient certifies locally or
publishes READY before the transfer, and no peer publishes COMMIT. Both recipients
leave both slots unfrozen and keep their exposed replay through frame 7. Every
offered row from 8 through 23 stays absent after late delivery, and both target
receipts stay at 7. This membership transition is distinct from physical eviction.

Run the pinned comparison once with each Godot editor and a separate output
directory. The comparison records physical observations, original wire bytes and replay
rows. It repeats every case in fresh processes.

```sh
python3 scripts/oracle/drop_history_launch.py --offline --godot "$editor" \
    --source-revision 25e8020d1a5fd40c4f16b37f97b5ec5329a8566d --output "$output"
```

The shared comparison covers the original retained and applied rows across
unequal frontiers, ring wrap, operation deadlines and combined packet loss.
Separate tests exercise each implementation's chunk layout. On both Godot
pins run:

```sh
python3 scripts/run_godot_tests.py --godot "$editor" \
    --suite res://tests/unit/test_peer_drop_backfill.gd --jobs 1 --results "$output/backfill.json"
```

The `loss_reorder` case loses chunk zero and delivers its retry after the
next chunk. The `conflicting_overlap` case preserves the existing actual
sample and refuses the following missing row. From the repository root
after the archive and toolchain verification above, run these library cases:

```sh
export CARGO_HOME="$PWD/.cache/reference/cargo"
export RUSTUP_HOME="$PWD/.cache/reference/rustup"
rust=$(jq -r '.rust.version' docs/reference/pins.json)
revision=25e8020d1a5fd40c4f16b37f97b5ec5329a8566d
source="$PWD/.cache/reference/fortress-rollback-$revision"
target="$PWD/.cache/reference/target/upstream-lib-$revision"
for case_name in \
    sessions::p2p_session::tests::inventory_donor_multi_chunk_reordered_installs \
    input_queue::input_queue_tests::conflicting_overlap_rejects_without_mutating_queue \
    sessions::p2p_session::tests::first_announced_donor_owns_the_grid_and_conflicting_values_fail_closed; do
    result=$("$CARGO_HOME/bin/cargo" "+$rust" test --offline --locked --no-default-features \
        --lib --manifest-path "$source/Cargo.toml" --target-dir "$target" -- "$case_name" --exact) || exit
    printf '%s\n' "$result"
    printf '%s\n' "$result" | rg -q '^test result: ok\. 1 passed; 0 failed;' || exit 1
done
```

These cases check ordered installation and immutable overlap in the source's
frame-aligned chunks. Godot slices a byte stream, so the two targeted suites
use different physical chunk schedules. The shared comparison above retains
the end-to-end original history checks.

### Coordinator silence on the version-6 candidate

The ordinary v6 observer build also compiles the coordinator-failover mode.

Run this once with each pinned Godot editor path and a distinct output
directory. The launcher selects the exact
archive-verified Fortress revision
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`.

```sh
python3 scripts/oracle/drop_history_launch.py --coordinator-failover \
  --godot /path/to/pinned/godot-4.3 --output .cache/reference/results/failover-4.3
python3 scripts/oracle/drop_history_launch.py --coordinator-failover \
  --godot /path/to/pinned/godot-4.7.2 --output .cache/reference/results/failover-4.7.2
```

Both runtimes read the same five-endpoint schedule. After six gameplay frames,
the router isolates target 4 without a graceful departure, holds follower
READYs addressed to coordinator 0, and cuts off 0 at 5.450 s. Every eligible
control travels through a 100 ms one-way link. The three surviving followers
receive the original PREPARE at 5.110 s. The source followers receive direct
coordinator INVENTORY at 5.110 s, and the Godot followers receive direct sibling
INVENTORY at 5.210 s.

Source endpoint 1 certifies cut 5 in terminal epoch 0 at 6.440 s, one second
after it last receives control traffic from 0. The other two survivors apply
the cut after receiving its COMMIT at 6.540 s. The supported Godot policy
terminates the pending barrier at 7.010 s with `PROTOCOL_FAILED` and
`peer_drop_unconfirmed/timeout`. All three survivors leave target 4 unfrozen.
Both runtimes retain the same original five-slot inputs and canonical callback
states through confirmed frame 4. The version-6 qualification records this
availability difference as a policy boundary.

Separate tests in a temporary copy of the candidate exercise fallback
eligibility at 999,999, 1,000,000, and 1,000,001 µs. A controlled authoritative
abort closes epoch 0. The test then replays the captured, addressed PREPARE
and INVENTORY bytes while the same-target, same-sequence epoch 1 attempt is
open. The live operation, cut, reports, frame frontiers, and membership stay
as they were before replay.

The launcher writes `coordinator-failover-receipt.json` after two matching
runs of the shared schedule and the candidate tests. The receipt records
the archive, tool and local source identities, outcomes, and SHA-256 digests of
the logs containing the addressed emissions, receipts, and histories.
