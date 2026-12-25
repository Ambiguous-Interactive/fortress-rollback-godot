# Peer timing, checksums and terminal events

`FortressPeerSession` enables lifecycle controls by default. Pass an optional
sixth `FortressLifecycleTypes.Options` argument to `configure` to select bounds
and intervals. Set `enabled = false` for an input-only session. All peers must
agree on the negotiated profile, including FPS and checksum interval.

Applications inject nonnegative, nondecreasing integer microseconds. Simulation
uses frame numbers and input bytes. Protocol timers never read a system clock.
Running `step` services timers before submitting inputs; continue calling `poll`
and draining packets, events and transitions while simulation stalls.

## Timing and interruption

| Default | Behavior |
| --- | --- |
| Quality report every 200000 microseconds | Exchange a full timestamp token and integer frame advantage. |
| Keepalive after 200000 microseconds without sends | Keep an idle link observable. Input and control sends postpone it. |
| Notify after 500000 microseconds without accepted traffic | Publish `network_interrupted` with the configured warning-to-timeout margin in milliseconds. |
| Timeout after 2000000 microseconds without accepted traffic | Publish `disconnected` and halt the fixed-membership session. |

Timers fire strictly after their interval. A delayed warning still carries the
configured margin. Accepted traffic from the negotiated
connection refreshes liveness. Wrong-source, wrong-era and malformed packets
cannot refresh it. Traffic after an interruption publishes `network_resumed`.
A terminated session cannot resume; create a new session and synchronize again.

Pinned Rust also uses strict thresholds for quality, idle keepalive,
interruption and disconnect. Quality sends refresh its shared send clock, so
a due quality report can postpone a keepalive. Rust refreshes receive time
after the connection and protocol-state gates, before dispatching the message
body. A body handler can therefore decline gameplay input after that refresh.
[Rust defaults](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L37-L44),
[Rust poll](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1764-L1807),
[Rust receive gate](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2502-L2558).

`network_status().peers` reports integer `round_trip_time_ms`, local and remote
frame advantage, averaged frame advantage and interruption state. The quality
ping token is this endpoint's own elapsed integer milliseconds, and every echo
resolves the gauge statelessly with a saturating subtraction, so lost,
reordered, duplicated or stale-era replies cannot freeze the reported RTT at an
earlier sample; a pong wider than the clock range measures zero and the next
report corrects it. A step or a remote departure refreshes the largest signed
average from the remaining remote endpoints; a bare poll reports the previously
sampled value. Both `network_status().frames_ahead`
and `diagnostics().frames_ahead` report zero as soon as the last remote leaves.
A `wait_recommendation`
event carries `skip_frames`, which equals the sampled skew. Advice publishes
when the skew reaches three frames and re-arms strictly after sixty. Applications choose
how to pace local frame submission. The library does not sleep.

An `input_delay_recommendation` event suggests a higher local input delay from the
largest peer RTT. It carries `player`, `current_delay`, `suggested_delay` and
`round_trip_time_ms`. The [integration guide](integration.md#suggested-input-delay)
explains when it fires and how to apply it.

## Game checksums

The profile's `desync_interval` selects saved frame boundaries; zero disables
exchange. Reports contain the game's complete 16-byte checksum, frame number and
negotiated connection identity. They never substitute a transport or packet hash.
The game must checksum its complete deterministic state in `save_state`.

Only completed, confirmed snapshot boundaries are eligible. A pending rollback
hides affected saved states until the driver repairs them; earlier unaffected
states remain eligible. `confirmed_checksums(include_boundary = false)` exposes
owned frame, generation and checksum metadata without copying snapshot payloads.
Predictive sessions schedule reports using the prior advance or recovery's
confirmation capped at its starting frame. A forward step samples confirmation
before it stages its local inputs. Comparison uses strictly earlier confirmed
boundaries, matching the source's save and input ordering.

Enabled peer checksum exchange also captures saved boundaries in lockstep
(prediction window zero). The core's optional `capture_confirmed_snapshots`
configuration defaults to false; the peer façade enables it for checksum exchange.
The pinned source emits no SAVE callbacks or checksum reports in this profile.
This additional Godot capture is a tested product extension, outside callback
parity for the prediction-window-2–8 source corpus.

A mismatch publishes `desync_detected` with an owned remote `peer`, `frame`,
`local_checksum` and `remote_checksum`. It halts advancement and attempts
redundant goodbye packets to the remaining links. Invalid, conflicting,
unreasonably future or overflowing checksum reports also halt explicitly.
Stale reports outside retained comparison history are ignored.

`network_status().checksums.verified_reports` contains a bounded counter per
remote peer. It counts retained reports actually compared with equal local
checksums, so applications can distinguish verification from transmission.

The `minimum_mesh_checksums` case sets interval and capacity to one in
a three-peer production mesh. It holds one direction's first checksum
reports while the other remote keeps comparing. It delivers newer reports
first, then releases the old reports in reverse order after their frames
expire. The case verifies real comparisons on each directed link before and
after the stale receipts. Those receipts leave the comparison inventory
intact. The `real_desync` case also gives one of three peers divergent state
and checks that capacity one still detects the first mismatching frame. The
local tracker's wire and endpoint retention boundaries are reviewed in
[input exchange](input-exchange.md#checksum-report-admission-and-retention-divergence).

```sh
python3 scripts/run_godot_tests.py --godot "$editor" \
  --suite res://tests/unit/test_peer_lifecycle.gd --filter minimum_mesh_checksums --seed 1701
```

## Closure and bounds

A successful local close stores `TERMINATED`. Remote loss and genuine event
publication failure store `PROTOCOL_FAILED`. A `step` that encounters a
terminal control failure returns its committed reason. Later calls return
`TERMINATED`; healthy transport pressure remains retryable.

`close(now_us, reason = 0)` accepts a byte reason, queues three best-effort
GOODBYE packets per link and halts the local game. Receiving GOODBYE halts the
fixed-membership game. Queue pressure can prevent transmission; the local
terminal outcome and diagnostic remain observable. There is no per-handle
disconnect or removal call: whole-session `close` is the only caller-initiated
departure, and one peer leaving is that peer closing its own endpoints. When
the automatic teardown runs after terminal commits, it reports shutdown
GOODBYEs with reason 255; caller closes keep the caller reason.

Lifecycle options bound averaging samples, retained checksum frames per peer
and session events. Input options separately bound endpoint events, packets and
transitions. Drain all publication queues each service iteration. Event overflow
preserves a reserved `event_capacity_exceeded` fatal diagnostic and halts
advancement; it does not silently discard a failure. Returned byte arrays belong
to the caller.

The [`bounded_soak`](../tests/unit/test_peer_session.gd) case runs 2048
fixed-time frames across 16 full 128-row queue wraps with four bounded silence
windows, mild deterministic loss/duplication/reordering, independent
original-input canonical checkpoints, pre-drain high-water assertions for
pending, receive, checksum, during-gameplay snapshot slots/payloads, plan,
event, transition, outbox and in-flight storage, and a bounded pressure phase
with distinguishable entries that reaches configured caps and checks exact
queued-entry preservation on refusal or fatal overflow. The
[`mixed_transport_mesh`](../tests/unit/test_peer_lifecycle.gd)
case runs a four-peer mesh with distinct directed reliable-delay and
unreliable-loss links, changing inputs through Hold/Block/Heal windows,
recorded withheld frames with delivery-attributed receiver rollback after
release, production retries, reliable ordering, canonical comparison and
all-endpoint eviction/history bounds. Both pass on Godot 4.3 and 4.7.2; the 4,000,000-frame live-heap
soak, exact 16,384-step Rust schedule and trace-hash parity remain open under
#24/#34/#43.

The default policy ends the match when a peer stops answering: the session
reports `PROTOCOL_FAILED` and every peer stops. The optional
`disconnect_behavior = CONTINUE` lifecycle policy instead freezes the departed
player's slot and the survivors keep playing. The frozen slot repeats the value
confirmed at the agreed frame, reports a `DISCONNECTED` input status and no
longer holds the confirmed frontier back. Confirmed history before that frame
never changes; the frames after it are resimulated with the frozen value. A
departure before the mesh confirmed any frame ends the match, because there is
no agreed value to freeze. Every peer of a mesh must use the same policy.
`CONTINUE` advertises retained-history and donor-transfer features in the handshake, so
a peer using the older drop tier is refused before gameplay. The membership view
stays fixed after a departure: `peer_ids()` keeps every original remote identity,
and `diagnostics()` flags the departed row while live rows carry no departure
flag: `departed` from the observed goodbye until the survivors agree the
freeze, then `dropped` with `freeze_frame` at the agreed cut. A survivor learns
about a third slot's death only through its own endpoint or a roster-bound
barrier message, never through status gossip: the wire cannot carry a
`disconnected` status, and a packet that tries is refused before it can move any
state. A barrier prepare that arrives before the survivor has observed the
departure itself is buffered until its own endpoint latches the death, with the
link timeout as the backstop, so no survivor freezes a slot on a packet's word
alone. Late packets from a departed identity are accepted and ignored.

### The coordinated drop

An automatic timeout departure opens the certificate only while a strict majority of the
membership epoch remains locally reachable: an endpoint that is terminated or latches an
interruption is unreachable, and the departed member counts toward the epoch until its own
certificate commits. A component without the majority ends the match with `missing_quorum`
and its reachable/membership counts instead of staging certificates toward a split-brain
fork. Goodbye departures keep the explicit path, and the last survivor keeps the one-member
freeze. An automatic timeout certificate additionally requires an independent witness: at
least one fellow survivor attests, in its inventory report and again in its certificate,
that its own endpoint for the target latched the departure (the silence flag or a
terminated endpoint). The coordinator re-checks the certification-time attestation against
the window report's attestation and ends the match with `missing_witness` when no surviving
follower attests, or with `conflicting_history` when the two attestations disagree. That
re-check is a consistency check, not an independent verification of the peer's endpoint
state; the protocol is not byzantine-resistant, and a peer that fabricates a consistent
report chain lies outside this tier's contract, as with the certified digest. The
attestation travels in the Godot-side barrier report; the pinned source owns no such field.

The last survivor also raises the cut through every retained actual input from the departed endpoint.
All of that endpoint's player slots must retain complete history through the same cut before any slot freezes.
Missing grouped history ends the match with `missing_history`; received original inputs are never replaced by an earlier frozen value.
A lockstep session (prediction window zero) keeps no rollback history, so its rollback
floor is the current frame; its last survivor still freezes at the confirmed frontier
while the departed endpoint's row at that frontier is retained.

With more than one survivor left, the survivors agree the frozen frame before
any of them freezes a slot. The survivor that owns the lowest surviving slot
proposes the operation. Every survivor reports its protected confirmed frontier
and a versioned per-player interval of retained actual inputs. The proposer raises
the cut to cover reported confirmation and target receipts, and commits only when
every survivor certifies complete retained history through that cut. A receiver
also refuses a candidate below its own captured target receipts, even when the
coordinator identity and proposed frozen value match.
A survivor only answers a proposal for a peer whose departure it observed
itself, so one peer cannot drop a live peer. The match holds while the barrier
runs: the survivors stop advancing, so the frames the cut needs stay retained.
`drop_barrier_timeout_us` bounds that hold.
Deadline equality expires a pending attempt before processing buffered barrier
messages, including a valid COMMIT. A commit accepted before the deadline stays
irreversible and can still be acknowledged again after the deadline.

The production peer test `pending_drop_holds_gossip_confirmation` holds an
original surviving input packet while an actual Goodbye starts the drop. It
delivers the packet before the certificate. Confirmation stays at frame 4,
the existing confirmed row keeps its bytes and statuses, and the peer cannot
export frame 5. The real certificate then freezes at cut 8 and confirmation
reaches frame 6. The `missing_actual_rows` case separately requires the
follower's higher receipt to raise the cut from 7 to 8.

Run both cases with either pinned editor:

```sh
python3 scripts/run_godot_tests.py --godot "$editor" \
  --suite res://tests/unit/test_peer_drop_history.gd --seed 1701
```

On Godot 4.3 and 4.7.2 the suite reported `"passed": true` with nine cases
in each fresh process. Removing the pending ceiling from `_confirmation_code`
reported `new surviving receipt gossip cannot advance pending confirmation`
with expected 4 and actual 6 on both editors. Changing the outer survivor
receipt fold in `_drive_proposer` from `maxi` to `mini` reported
`the cut includes the highest target receipt` with expected 8 and actual 7.
That control also changed frame 8 from confirmed original bytes to disconnected
frozen bytes.

The survivors then certify the value they freeze on. Every survivor answers
the proposal with its protected frontier and exact retained actual intervals.
The proposer selects the receipt-raised frame, reads the departed slots' values
at that frame and sends the final candidate. Every survivor checks its retained
actual coverage and computes the digest of its own frozen value. If rows are missing,
the proposer selects the lowest-slot survivor retaining the entire missing interval
for every target. That donor can differ from the proposer. It sends fixed-width,
frame-major rows to every survivor before certification.

The donor owns the exact journal through retries. A transfer contains at most 64
chunks of at most 1024 bytes, reduced to fit every survivor's advertised packet
budget. Each service call attempts at most four chunks. Donor service rotates
between survivor links, so refused early links cannot starve a later healthy link.
Each link keeps its own ordered chunk cursor. Lost and reordered chunks
are retried; changed duplicates, wrong donors and conflicting retained overlap
end the match. All target overlaps and suffix capacities are validated before any
target is installed. New actual rows use normal rollback correction.
Plan retries and donor rounds take separate publication turns. A refused plan
remains immediately retryable while already planned links receive their retained
chunks. The proposer sends no donor chunks to a link before its plan is accepted.
A completed follower-donor round yields to a due certificate.
The plan also announces the final candidate, preserving progress with an accepted
one-packet output queue even when service calls match the 50-millisecond retry
interval. Applications still need a deadline sufficient for their transfer and
service cadence.
Refused prepare, inventory, history-plan, ready-certificate and commit controls remain eligible for immediate retry
after output drains. Each survivor's accepted send keeps its own retry interval,
so pressure on another link does not repeat that survivor's control early.
Every survivor then certifies the frame, the digest and its complete resulting inventory. The
proposer commits only after every survivor certified the same pair. The commit
is irreversible and freezes the departed slot at the certified frame, so the
survivors keep one confirmed history and one frozen value instead of splitting
at their own frontiers.

The proposer retries COMMIT every 50 milliseconds while a non-coordinator
participant has not acknowledged it. Every acknowledgement reaches every
survivor. A follower retains a peer's acknowledgement even when it arrives
before the follower applies the COMMIT, because every participant certified the
same value before the proposer committed. The negotiation deadline only
expires pending agreements; an irreversible commit remains retryable after
that deadline. Each acknowledged survivor stops receiving retries while other
acknowledgements remain missing. A survivor repeats its acknowledgement for a
matching duplicate commit, including after its slot freeze. Acknowledgements
must match the certified frame and value; once every non-coordinator
participant acknowledges, commit retries stop. Neither duplicates nor
acknowledgements freeze the slot again or repeat `peer_dropped`. The exported
`peer-drop-commit` cell withholds the first real COMMIT, requires the later
exact-byte retry, and continues the canonical history after both survivors
commit ([#166](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/166)).

The coordinator stays fixed for the operation. If it stops delivering control
traffic before survivors receive its COMMIT, the pending operation can time
out. The [five-endpoint silence witness](oracle-p2p.md#coordinator-silence-on-the-version-6-candidate)
observes this terminal outcome with original confirmed rows preserved.

The barrier refuses a stale operation, a prepare of another connected era, a
duplicated certificate and a commit that arrives without the local
certificate. A proposal whose carried survivor roster the receiver cannot
reproduce is refused before it joins the agreement, and a replayed proposal
or value of an operation that already closed is refused outright. An
identical READY retry remains idempotent; a repeated certificate
that changes its cut or value digest ends the pending operation with `conflicting_history`.
The survivor set is fixed when a local barrier opens. If a member
of that set disappears before commit, the barrier reports
`peer_drop_unconfirmed` with `participant_lost` and ends the match. It cannot
reduce the certificate requirement by omitting that survivor. A departure
after a confirmed commit does not undo the decision. Two targets observed gone
in the same service turn before a barrier has a digest or certified value share
the surviving roster: the first barrier drops the jointly departing target from
its participant set, discards pre-digest reports answered under the old roster
and retries the corrected prepare, so both departures certify without a partial
freeze (`test_peer_drop_simultaneous.gd::same_step_multi_drop_majority`,
`::same_step_stale_answer_race` and `::same_step_pre_digest_commit_ack`). A
pre-digest `COMMITTED` report cannot seed an acknowledgement before a digest
exists. Once a barrier has a digest or certificate, or
a target departs in a later turn, two departures that overlap one operation fail
closed on every survivor that can still observe the lost participant. A survivor whose operation is still pending reports
`participant_lost`, freezes no slot and ends the match. A survivor that already
committed keeps its certified freeze, which no abort can rewrite, but also ends
the match when the departed member belongs to that operation's fixed
participant set and had not acknowledged the commit. This closes the
READY-to-commit ordering uniformly: the committed survivor cannot keep a frozen
match running while another survivor ends the same operation ([#425](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/425)).
A serial second departure after every participant acknowledged the first
commit keeps the one-member freeze and opens a new operation for the second
departure.

The pinned source checks participant loss only while its operation is not
committed (`active.phase != CoordinatedDropPhase::Committed`,
`src/sessions/p2p_session.rs` around lines 2395-2412), so a committed survivor
there could keep running while a pending one failed closed. This tier uses its
commit acknowledgements to extend the check to a committed operation that is
not closed everywhere. That is a deliberate stricter behavior for the fixed
participant set, not a claim of complete pinned parity. A committed follower
repeats its own confirmation for a bounded window, so one lost
follower-to-follower report does not turn a later serial departure into a
terminal case. If a participant departs before its own confirmation reached a
committed survivor, that survivor ends the match and broadcasts a
`participant_lost` abort. The coordinator needs no separate confirmation: its
own COMMIT is the acknowledgement every survivor received, so its departure is
a serial drop. A committed survivor accepts that abort even when its
own local acknowledgements look complete, so the unconfirmed survivor can end
the whole operation instead of leaving one participant running. The sender
holds the match and repeats the abort for a bounded window; the accepting
survivor acknowledges it before ending, so a matching abort stops the retries.
A lost abort never makes two survivors continue on divergent histories: only
the survivor that received every confirmation can keep running.

A certificate that names another value ends the match with
`peer_drop_unconfirmed` and the reason `conflicting_history`, because the
survivors would otherwise freeze different values for the same frame.
A follower also compares a coordinator's frozen-value backfill with its own
retained actual cut row before issuing a certificate. An early backfill and a
matching proposed digest cannot override that local history.
A remote donor yields certificate service to retained-history retries after any survivor accepts READY.
A refused certificate on another link cannot starve a healthy survivor waiting for lost original chunks.

Every field that decides the agreement is derived locally. The target set, the
connected eras and the coordinator are re-derived from the roster, so a peer
that does not own the lowest surviving slot cannot propose and a message that
names another target set is refused. Every phase must match the exact operation,
coordinator, coordinator era and target slots with their eras. Only the coordinator
can send a prepare, frozen-value backfill or commit. Historical chunks must come
from the donor named by the immutable coordinator plan. An invented future operation cannot
replace the locally derived one. The digest of the frozen value is a
consistency check between the survivors, not an integrity primitive.

The barrier publishes `peer_drop_pending` when it starts and `peer_dropped`
with the agreed frame when it commits. A barrier that cannot agree publishes
`peer_drop_unconfirmed` and ends the match. No common frame window, timeout,
unavailable history or an invalid committed cut cannot authorize a local freeze.
This matches the pinned barrier's failure policy: survivors must never continue
with independently selected, uncertified frontiers.

The barrier is a Godot-scoped tier. It carries the pinned source's operation
identity, its prepare, its inventory report, its backfill, its all-survivor
certificate and its irreversible commit, but it keeps its own byte layout and
its own rule for choosing the frame: the pinned source lets every participant
derive the cut from the inventory reports, while the Godot tier's proposer
owns the selection and sends the final candidate. The pinned wire participant
list is carried as the survivor roster's digest in every barrier payload: the
digest covers the full fixed roster without its departed members in slot
order, and a receiver validates it against its own derivation, so a proposal
whose survivor set it cannot reproduce never joins the agreement. The pinned
operation sequence composes the era-derived number (the reviewed pinned
derivation is the highest target era plus one, exactly this tier's rule) with
a bounded closed-operation journal: every committed or failed operation is
journaled with its full identity, and a replayed proposal or value of a
closed operation is refused while commits and acknowledgements stay
answerable. The barrier controls' retransmission record is explicitly
bounded: one accepted-send entry per live destination, with a departed
member's entry evicted on the next send sweep. The pinned-source trace
comparison names the extended fields: the drop-history differential corpus
captures the coordinator's survivor-link proposal beside every other barrier
payload and byte-compares the carried roster digest on each shape under its
own diagnostic, with the fixture's documented derivation recording that the
digest covers exactly the roster the pinned prepare names; the corpus
corrupts the digest on every payload shape in its negative controls
([#414](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/414)).
See [source observations](oracle-p2p.md) for the comparison boundary and
[the example](peer-example.md) for visible faults.

#### Unequal confirmation frontiers

Every public freeze must preserve the session's exposed confirmed history.
A public freeze refuses a cut below the protected confirmed frontier before
input queues or replay history change. Barrier participants advertise that frontier
and their rollback floor separately, alongside exact retained actual intervals.
The raised cut must cover every frontier and retain every needed row; otherwise
the match ends instead of rewriting a survivor's confirmed history.

The `freeze_validation_edges` case in `test_peer_drop_history.gd` pins the
public `Session.freeze_player_with_value` and `validate_player_freeze` edges.
Local or out-of-range players return `INVALID_PLAYER`; wrong widths, including
an empty array payload, return `INPUT_WIDTH`; a future unreceived cut returns
`HISTORY_UNAVAILABLE`; cuts below `confirmed_freeze_floor` and invalid frames
return `INVALID_FRAME`. Every refusal keeps `frozen_frame` at -1, the pending
rollback and retained inputs intact. An active recovery batch returns `BUSY`
without freezing. After a certified freeze, an idempotent second call with
another frame and value returns `OK` and preserves the first cut and value;
recovery rewrites the replay tail to that first value with confirmed rows
through the cut and disconnected rows after it. On Godot 4.3 and 4.7.2 at seed
1701 the case passes 186 assertions per repeat in two fresh processes per
invocation. Three targeted production mutants (removed width check, removed
frozen-slot guard, wrong history error mapping) each failed a named assertion.

The Godot tier backfills missing actual ranges when one survivor retains the
whole required interval for every target. Missing donor history, capacity failure,
conflicting overlap or expiry ends the match without a local-frontier fallback.
The deterministic byte-transport tests cover this recovery. The exported
`peer-drop-missing` label now exercises the same transfer in real SignalFish
rooms: the departing page withholds its original frames four through six from
one survivor at the direct-transport send boundary, the other survivor remains
the complete donor, and both pages certify the agreed cut only after the
missing bytes are installed. The donor's first retained-history chunk is also
withheld on the donor's real link to the recipient, and the donor resends it
on the next round before the recipient can install. The validator requires the
donor interval, the installed transfer, chunk zero, a later chunk-zero resend
and the continuing canonical history. The `peer-drop-missing-lost` cell withholds
every donor chunk on that same real link for the whole retry window. The barrier
expires, both survivors terminate with `timeout`, no slot is frozen, the
recipient never installs the interval, and each survivor compares its pre-cut
confirmed prefix with independently reconstructed original inputs.
The `peer-drop-commit` cell withholds the first coordinator COMMIT after
certification and the first follower commit acknowledgement after it freezes
the target. Identical copies queued at the same transport-clock sample are
withheld together. The validator requires a later exact-byte retry on each link,
decodes each packet against the sender's role and the shared operation, and
requires the coordinator to have received the follower's acknowledgement.
Both survivors continue through 38 canonical comparisons. The
[source comparison](oracle-p2p.md#donor-retention-at-the-live-recipient-bound)
covers retained history and the coordinator-silence policy. The release
prerequisites stay in [#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48).
`CONTINUE` terminates a match when no eligible donor retains the required actual history.
In the supported predicting mesh, a donor includes each still-live recipient's highest
contiguous actual receipt for the target slot in its confirmation limit. If the recipient
has never received frame F, that receipt keeps the limit below F. The prediction window
keeps the donor's rollback floor at or below F, even at startup. Reclamation releases
rows below the floor. If an append reuses the floor row's physical slot, the queue keeps
that row in separate owned storage.
This protection holds while the recipient stays in the confirmation fold and the target
slot remains active. Incomplete donor coverage and participant loss have their own
refusal paths.

The minimum-capacity test uses an 18-row ring. The recipient misses target inputs from
frame 8 while the donor receives through frame 22 and overwrites the old physical slot
for frame 4. The donor still supplies the full original suffix from frame 8. Both survivors
certify cut 22 and continue with matching canonical histories. The shorter control
receives through frame 8 with no ring wrap. A separate test advances the real source
past an old requested range. An already captured journal keeps the original bytes,
and a fresh journal refuses that evicted range.

A four-endpoint test covers a selected donor leaving during recovery. Two recipients
lack the target's original frame 8 and adopt the same plan, and the donor publishes
the original chunk to both. Delivering it lets all three survivors certify cut 8 and
continue with matching canonical history. Delivering the donor's Goodbye first ends
both recipients' sessions with `participant_lost` for the pending target operation.
Neither slot freezes. Late copies of the original chunk install no rows, and both
recipients keep their exposed frames and confirmed replay samples. The same
delivery and Goodbye outcomes are exercised after physical ring reuse at the
[prediction limit](oracle-p2p.md#donor-retention-at-the-live-recipient-bound).

The live missing-history receipt requires the proposer to open at confirmed
frame 2 and the donor at frame 3. Withholding the donor's inputs from the departing
page keeps its receipt for the donor's slot at 2. The departing page still reports
receipt of the proposer's original frame 3 to the donor. Separately, it withholds
its own original frames 4–6 from the proposer, which recovers them from the donor.
At barrier opening, the proposer has target inputs through 3 and the donor
through 6. The receipt checks every slot's confirmed input and status at each opening
frontier before and after the certificate, the matching drop event at cut 6 and 38 original canonical prefixes
per survivor.

The recovery, all-chunks-lost and overlapping-departure cells also have
live Chromium–Firefox receipts on both engine pins. See the
[retained-history issue evidence](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/188#issuecomment-7226063472).

The agreement runs in real sessions, not only in unit tests. Three peer
sessions on the deterministic test transport play, one peer stops answering,
and the two survivors notice the silence, agree one frame, publish the drop
and keep one confirmed history; a second departure leaves one survivor that
freezes the slot on its own frontier and keeps the match running. That
session-level witness covers the barrier and the match around it. Native
six-player sessions also cover two local handles per endpoint, with interleaved
and reversed ownership, against independently reconstructed confirmed history.

The exported Chromium `peer-drop` witness runs three pages in a real SignalFish
room on both pinned engines. One page stops servicing its rollback endpoint
after seven samples while keeping its SDK connection. The survivors exchange
barrier controls over actual WebRTC, agree the frozen sample and continue
through 40 samples with confirmed canonical-history checks. The
`peer-drop-corrupt` control must fail that continuation check. This is injected
endpoint silence. The `peer-drop-close` case additionally closes every
constructed RTC connection and all six channels on the stopped endpoint before
survivors enter agreement. Their surviving link continues actual direct packet
delivery; unavailable links select bounded relay fallback and send binary bytes.
The stopped endpoint does not consume relay bytes, so this does not establish
relay-delivered barrier agreement. Signaling membership remains frozen.
The separate `peer-drop-relay` cell closes every RTC connection and channel on all three pages before agreement.
Survivors use bounded fallback to exchange addressed SignalFish relay certificates and commits, then continue canonical gameplay.
Its validator binds the received packet bytes to the original sender, session, operation, target era, agreed frame and frozen-value digest.
Actual relay receipts are required; binary sends or route-selection counters alone cannot qualify agreement.
The `peer-drop-answer` case drops the follower's first actual inventory report at the RTC send boundary.
An exact-byte report retry precedes certified agreement and canonical continuation on both engine pins.
The `peer-drop-missing` case withholds the departing page's original input frames four through six on
one direct link. The other survivor is the selected donor; its bounded journal installs the missing
rows before certification, and both survivors continue canonical history. The donor's own real link
withholds its first retained-history chunk, so it resends chunk zero before the recipient installs.
The validator requires exactly frames four through six (no overlapping packet range),
the donor identity, the installed interval, chunk zero, a later chunk-zero resend and the agreed cut.
The `peer-drop-missing-lost` control withholds every donor chunk until the barrier expires. It requires
a failed barrier, `timeout` on both survivors, no `peer_dropped` event, no frozen slot, no installed
interval, every donor journal chunk dropped at least twice, an unchanged pre-cut confirmed prefix
against the independently reconstructed original inputs, and no frame advance from a post-terminal
step or poll. A committed, frozen or continued receipt fails the control.
The `peer-drop-donor-process` cell uses the `peer-drop-missing` schedule in
a three-player room. The recipient holds the donor's exact original chunk
after it arrives over WebRTC. The delivery control dispatches that chunk,
installs the original rows and commits cut 6. The physical case closes the
selected donor's browser context at the same hold. Both remaining sockets
receive SignalFish `player_left` for the donor and the adapters detach their
meshes and require a restart. The recipient's adapter refuses the exact
held chunk. Its rollback barrier remains pending, with the same confirmed
simulation and replay prefix and neither slot frozen.

The `peer-drop-overlap` case uses four exported clients in a fixed room. After the first peer goes silent, the coordinator
receives both READY reports and withholds COMMIT to one survivor. Another survivor receives the original COMMIT at the
direct boundary, closes its endpoint before dispatch, and stops sending. The two remaining survivors end for participant
loss. The coordinator retains its freeze, while the pending survivor has no freeze. The witness checks the original
confirmed inputs and rejects a receipt with the withheld COMMIT entry removed.
Chromium and Firefox passed this cell on both pinned engines. The
[#442 delivery record](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/442)
links the source-bound packet receipts and the serial departure control.

The `peer-drop-second` case departs one page after seven inputs and a second page after twelve.
The remaining survivor certifies the first cut, then observes the second departure and
freezes that slot on its own confirmed frontier; this is a one-member freeze and no second
barrier opens. It continues to 40 inputs. The validator requires both published frames and
the first pending publication, both departing identities, the first operation's commit
acknowledgement, a second freeze equal to the confirmed frontier at observation, and 30 active
plus 38 canonical prefix comparisons.

The `peer-drop-second-after-ack` case stops the second page before it samples
turn 8. Both survivors have observed the first COMMIT and the proposer has
received the required acknowledgement. The `peer-drop-second-last-turn` case
stops the second page after both survivors confirm original input turn 39.
Both cases bind the applied release to the first operation, read the second
frozen byte from the survivor's finalized inputs and compare its canonical
history through boundary 42. The controls move dispatch before acknowledgement,
substitute a stale release and change the applied frozen byte.

The `peer-drop-rollback` case makes both survivors predict frame seven before the departing
page submits its eighth input. Both survivors hold a real actual-input correction pending at
frame seven when the departure is observed; the agreed cut settles at seven because the held
packet reached both survivors before the barrier observed the departure. The validator requires
the pending marker captured before the freeze, a drained held outbox and a send that covers it,
the cut at seven, the certified freeze and the canonical 38-prefix continuation. A cut-six
record means the held packet did not arrive and is rejected.
The `peer-drop-foreign` case has the non-coordinating survivor publish a well-formed prepare for
the real departed target while the agreement is pending. The coordinator receives the exact bytes
at the RTC boundary and refuses them because only the survivor that owns the lowest surviving slot
may propose; its committed cut, frozen value and continuing canonical history are unchanged. The
validator requires a delivered proposal whose refused cut, digest and coordinator-gate reason match the forged payload,
no agreement change and no forged cut in the freeze.

Room departure takes the membership fence, not the `CONTINUE` drop path. A
live roster change (`player_left`, `room_left`, a join, a reconnect or a
connection failure) ends the frozen membership; the seam latches
`restart_required`, detaches the mesh and refuses plans and bytes, and the
survivors stop instead of opening a barrier. A killed process reaches the
same fence: the `peer-drop-process` witness closes the departing page's browser
context after seven inputs, the server announces the closed socket, and both
survivors fence while the departed page publishes no row. A killed OS process
is expected to reach the same server path when its socket closes, but the
witness closes the context and does not separately kill the process. The Node
harness reads the departing identity and verifies the page is still holding a
healthy, authenticated room connection immediately before the close, because
that page cannot publish it afterwards. The server-notice wait is bounded at
ten seconds; the local server notices a closed socket in milliseconds. A
coordinated drop may
commit before the room event arrives; its certified freeze stays valid, but
the changed roster still ends the match because the fixed membership no longer
holds. The `peer-drop-room-after-drop` witness commits a coordinated drop,
runs the canonical continuation to 40 inputs, then leaves the room; the
survivors record the certified cut and frozen value, the 38-prefix canonical
history and the terminal fence together. The `peer-drop-room-before-drop`
control delivers the room event while the barrier is pending and proves the
fence leaves the pre-drop canonical history unchanged with no certified
value; the control parks the barrier after its pending event so the ordering
is deterministic, and it does not claim a live commit race. The application needs a
new session ID and a new frozen roster; the witness checks that no survivor or
live-roster entry takes the departed slot, and a later joiner requires a new
session. Endpoint silence while the room roster is unchanged remains the only case that
`CONTINUE` may resolve. The exported `peer-drop-room` label exercises this on
Chromium and Firefox for both pinned engines: the departing page leaves the
room after seven inputs, the survivors observe `player_left`, latch
`restart_required`, keep their frozen slots, publish no drop and submit no
further input, and `peer-drop-room-continue` proves a post-fence step fails
validation with `peer_drop_room_continued`; `peer-drop-process-missing`
withholds the server event and proves both survivor fence waits fail. The
live barrier checklist is in
[#166](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/166).
The [parent task](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48)
owns broader drop qualification. The earliest and latest serial departure
timings are tracked in
[#531](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/531).

## Downloadable observations

`peer.diagnostics()` returns a fresh JSON-compatible dictionary with schema
`fortress-peer-diagnostics-v1`. It includes current/confirmed frames, lifecycle,
terminal reason, failed request frame and `failure_kind`, pending correction, and
the shared engine's
[completed work statistics](session.md#completed-work-statistics), per-link retained
input backlog, RTT and pacing. Links use stable indices in `peer_ids()` order;
the report contains no transport identities or handshake tokens.

`failure_kind` identifies the first failed `SessionTypes.Kind.SAVE`, `LOAD` or `ADVANCE` callback;
-1 means no callback failed. It survives event drains and later rejected calls.

A terminal diagnostic retains its cause and both checksum hex strings on a real
desync. Event drains do not erase that diagnostic, and modifying a returned report
cannot change it. Reports omit SDK configuration, room codes, player names/UUIDs,
connection identities, game state and input payloads by default. Failed agreement reports
identify the incompatible field without exporting either value.

The online example's **Diagnostics** button downloads `fortress-diagnostics.json`
in browsers and copies JSON to the clipboard natively. It adds engine version,
active relay count and retained transport queue counts. It requires neither
`user://` persistence nor browser storage. Share the file alongside the visible
failure and reproduction steps. Export before **Leave / new room** to retain current transport queue counts.
The next connection creates a fresh application match and resets its diagnostics.

## Opt-in canonical divergence evidence

Set `Config.diagnostic_trace_frames` before `configure` to retain a local canonical
window (1–128 frame boundaries; default zero). The peer report then includes
`trace` with schema `fortress-canonical-trace-v1`. The expert session exposes the
same window through `diagnostic_trace()`. Driver-only clients use
`driver.diagnostic_trace()` without retaining the expert session. Both return
owned local evidence, including after callback failure and inside `step_completed`.
An unconfigured driver or disabled capture returns `{}`; replacing the session
exports only the new session's evidence. Save an export before replacement to keep it.
Callers decide whether to save or share these canonical payloads.
Disabled sessions retain no trace
payloads and preserve the default diagnostic report shape and game callbacks.

Each sorted frame contains hex-encoded canonical `SAVE` bytes and its checksum,
plus successful `ADVANCE` input bytes and prediction/confirmation status for every
player. State at frame F precedes input F. `state_available` distinguishes an
empty saved state from a frame without a SAVE callback. Tracing adds no game
callbacks; profiles without SAVE callbacks can therefore contain only inputs.
Rollback removes invalidated later states and replaces replayed inputs with their
corrected values. The window follows the simulation back to the restored frame, so
a rollback that rewinds past the window still records the frames that follow it
instead of losing the divergence region. Failed callbacks never claim completed
input application.

The first detected peer mismatch freezes the window with its frame, peer index,
both checksum domains and `source = "peer_checksum"`. A local sync-test canonical
snapshot mismatch also freezes it, with `source = "sync_test_snapshot"` and peer
index -1. Its remote checksum field contains the first-save checksum.
`original_state` and `resimulated_state` hold the exact compared bytes in hex,
even when the frame has left the window. An empty string represents a valid empty
snapshot. A null `resimulated_state` means the comparison snapshot was unavailable.
Canonical mismatch detection can catch equal checksums. This local evidence
survives termination, event saturation and event drains, and every report belongs
to its caller. The first reported mismatch identifies the saved boundary that
failed comparison.

Choose history long enough for the checksum interval and delivery delay.
For sync-test, a window of at least `check_distance + 1` rows when within the
128-row limit preserves the last resimulation's input prefix and forward row.
`snapshot_available` reports whether the frame window holds the mismatch
boundary. A late mismatch never expands the window.
The canonical row payload ceiling is
`frames * (max_snapshot_bytes + 16 + player_count * input_width)` bytes.
Opt-in sync-test with positive check distance reserves two more snapshots.
`max_payload_bytes` includes this reservation and `retained_payload_bytes`
reports the bytes held by the rows and comparison. The explicit
session storage budget also reserves bounded record metadata and application
metadata. This is a payload reservation, not an engine heap-size guarantee.
Compact trace JSON is bounded by `max_export_bytes` (hex doubles payload bytes, with
bounded metadata and JSON escaping overhead); pretty-printing adds whitespace.

Applications may set `diagnostic_seed` and `diagnostic_version` (128 UTF-8 bytes
each), and `diagnostic_replay_command` (512 UTF-8 bytes). Seeds are strings to
preserve wide integer values. The command is descriptive text and is never run.
Leave it empty when the application has no exact replay command. The library
cannot infer application versions, seeds or how to restore an application's state.

Serialize diagnostic dictionaries with `FortressDiagnosticTrace.to_json(report)`;
pass `false` as its second argument for compact JSON. This preserves accepted Unicode,
control characters and literal backslashes while emitting standard JSON escapes.
Godot's `JSON.stringify` alone can emit nonstandard `\v` or literal control characters.
The online download, replay failure download and offline reproduction result use this serializer.
The independent `scripts/reference/diagnostic_json.py --godot <editor>` probe strictly
decodes their file bytes and replays the decoded canonical windows on both CI engine pins.

Opt-in exports intentionally disclose the game's saved bytes, input bytes and
these application-supplied metadata strings. Review their content before sharing;
they can themselves contain sensitive data. The library automatically excludes
SDK configuration, room/player identities, connection IDs and handshake tokens.
The online example offers an explicit checkbox before Ready and defaults to disabled.
Its 120-frame local capture includes the integer game's seed and version.
Use the [offline diagnostic player](diagnostic-reproduction.md) to restore a captured
window and locate the first different canonical state in another game build.
The complete cross-platform diagnostic workflow remains tracked in issue #42.
