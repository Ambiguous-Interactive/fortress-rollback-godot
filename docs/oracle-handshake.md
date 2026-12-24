# Development handshake differential

This gate compares the production Godot byte endpoint with the **actual pinned
upstream `P2PSession`**, not a second implementation of the handshake algorithm.
The shipped addon still has no Rust dependency. This is a development tool for
P2 (#31) and the handshake slice of the P2P oracle (#59); it does not establish gameplay
input exchange, WebRTC delivery, browser multiplayer, or full P2P parity.

Run after the normal pinned reference tool setup, with Java 11 or newer installed:

```sh
python3 scripts/oracle/handshake_launch.py --godot godot
```

The launcher downloads the upstream-pinned TLC 1.8.0 jar once and verifies its
recorded SHA-256. Subsequent `--offline` runs require the verified cached source,
Cargo dependencies, toolchain, and jar. `--output` selects an owned result directory;
the launcher removes an old receipt before attempting any setup or work.
The minimum/current engine matrix runs this command with each pinned Godot binary.

## Actual upstream boundary

The Rust binary uses only public upstream APIs: `SessionBuilder`, a fake
`NonBlockingSocket`, an injected `ProtocolConfig.clock`, seeded protocol randomness,
`with_handshake_trace_capacity`, `P2PSession.handshake_trace`, and `events()`.
It enables the optional `handshake-oracle` Cargo feature, which enables the existing
upstream `trace-validation` recorder. Ordinary session and queue oracle builds
retain their previous feature set. No upstream source patch or observation hook
is added.

The fake socket preserves actual outgoing `Message` objects. The scheduler delivers
a cloned observed request as an explicit request or reply, using public serde
serialization/deserialization to change the echo, peer connection, or configuration.
The upstream session itself decides whether to accept, bind, advance, retry,
fail, or report timeout. Incoming source attribution is passed through the real
socket boundary. Raw upstream packet headers, wide values, messages, trace
snapshots, and application events are stored before projection.

Godot receives the equivalent scheduled messages through the production
`FortressProtocolCodec` and `FortressHandshake.receive`. The caller supplies
upstream-observed send tokens to the Godot endpoint. Tokens are converted from
upstream u32 to 16 little-endian bytes with zero padding; identities are never
renumbered independently for a send or a reply. Connection IDs similarly retain
their u32 value in eight little-endian bytes. Digests remain exact eight-byte hex,
never JSON numeric values on the Godot side.

The current source pin uses compatibility version **6**, which projects to
Godot **1**. The incompatible control uses upstream **7**, which projects to
Godot **2**. The previous reviewed pin uses the equivalent **2** and **3**
pair. The source revision selects the exact version pair before projection.
Raw upstream versions remain available in every artifact. Other shared fields
and oriented mismatch values are compared directly. Godot-only roster, neutral
input, delay, formats, and checksum-algorithm policy are outside this differential.

## Executed cases and evidence

The bounded corpus covers matching completion; duplicate and reordered replies;
an unknown echo carrying a poisoned config; wrong transport source; wrong bound
connection; all eight upstream mismatch fields in both request and reply paths;
locked mismatch precedence; and continued answering after sticky incompatibility.

Retry and timeout thresholds are tested at equality and **one microsecond after**.
Timeout is emitted once, followed by retry and eventual successful synchronization;
it is a notification rather than a terminal disconnect. A request at 190ms
refreshes the reply send timer, suppressing a retry at 201ms and 390ms, then
allowing it at 390ms plus one microsecond. `timeout_report_retry` isolates the
reporting poll: one retry at 200ms, then a poll at 1200ms that reports the
timeout and sends again in the same call.

Each upstream and Godot process runs twice. Comparison includes every operation,
ordered emitted handshake packet, application event (including progress counts,
request counts and elapsed milliseconds), and relevant post-transition snapshot.
Mismatch reasons preserve field and ours/theirs orientation. A partial result,
unknown or duplicate field, boolean or float in an integer field, altered token, changed packet,
missing event, changed remaining count, or altered timeout duration is rejected.
These negative controls run against the actual result, with rejection localized
to the affected operation. The matching case changes the duplicate reply's
token to another outstanding token while preserving its disposition. The
comparator identifies the changed token field and the launcher retains the
mutated trace and diagnostic. Receipts record source, binary, submitted scenario,
raw upstream trace, and model artifacts by SHA-256. The launcher checks both
executable fingerprints again before publishing success.

The existing scoped runtime tests cover Godot-specific wrong-session fences,
caller token reuse, owned buffers, bounded queues, and atomic rejection. Those
policies cannot be inferred from a Rust protocol that lacks those exact fields.

## Bounded model projection

`handshake_formal.py` sends the observed Godot matching trace to the **pinned
upstream full TLC trace checker** for `SyncHandshakeV1`. The scheduler prefix is
an audited copy of the pinned matching scenario: the remote environment answers
requests, duplicates a reply, and delays B until after C. Every p1 send/reply action
must align with an emitted Godot record. p1 phase, remaining rounds, and accepted
token sets come from those records. A single raw-token-to-bounded-token map retains
A/B/C relationships. The positive trace must be accepted. A derivative changes
the observed ignored duplicate into an additional decrement and must be rejected
by TLC at that action. A parser crash or unrelated tool error cannot count as a
successful negative control.

The separate `godot-observed-mismatch` trace uses the first two Godot records
from `reply_num_players`. The emitted request carries two players and the
scheduled reply carries three, both with four-byte input. The pinned scheduler
models p2 handling the request and returning the same token with its own
configuration. Godot's ordered begin, send, and reply records bind p1 to that
schedule. The matching echo leaves two rounds remaining and accepts no token.
The sticky mismatch projects to `Failed`, even though the internal phase
still reads `synchronizing`. The reason values come from the drained
incompatibility event. The four-row trace must pass TLC. Changing only p1's
event count from one to zero at step 3 must violate `EventuallyTraceConsumed`.

The `godot-observed-timeout` trace uses `timeout_report_retry`, an ordinary poll
sequence with no reply: a begin, a poll just after the 200ms retry interval, then
a poll after the one-second deadline. Godot reports the timeout and sends its
retry inside that last poll, so the trace takes a `SendSyncRequest` prefix the
pinned `timeout.ndjson` does not spell out, then the pinned `TickTimeout` and
`ReportSyncTimeout` rows, then the observed retry. `TickTimeout` stands for the
deadline crossing: it is the only modeled clock, and no send may appear between
it and the report.

The projection derives the whole transition schedule from the submitted poll
times and the harness's pinned `retry_interval_us` and `timeout_us` values, and
requires every observed record to match it. A missing retry, an extra send, an
early report or a report whose elapsed value disagrees with the begin-to-poll
time are all rejected before projection. Each send token maps to a bounded
request identity in order, every request must advertise the first send's config,
and the elapsed milliseconds are recorded in the receipt rather than modeled.
The six-row trace must pass TLC. Changing only p1's timeout event count from one
to zero at the report row must violate `EventuallyTraceConsumed`.

The receipt records every scheduler digest, every trace pair, the reported
elapsed value, every control's consumed prefix, the checker transcript digest,
and the pinned checker, model, and TLC digests.

Each verdict is bound to its case by name. The checker prints a case's TLC
output above its own `PASS` line, so the binder takes the text since the
previous verdict line as that case's counterexample. The expected prefix comes
from the mutated row, whichever projection produced that row: a control that
stops at row `n` prints `traceIndex = 1..n`. A reordered or renamed case, a
duplicated verdict, an accepted trace that prints a counterexample or claims a
rejection, or a control that stops on a different row fails the gate instead of
lending its block to a neighbour. Every line that starts with `PASS` and a space
must be a complete verdict, so an extra or malformed line fails the gate instead
of disappearing from the parsed set.

The prefix check proves the mutation stopped at its declared row; it does not
read the TLC variable that the mutation changed. A model change that made
`EventuallyTraceConsumed` fail at the same row for a different reason would
still project, so the control is row-local, not cause-local.

These projections check single-endpoint paths against the bounded model.
The second peer's scheduler and handler rows are modeled environment actions.
The model has two
configuration fields (player count and input width), two successful roundtrips,
three request identities, and a three-message network. It omits byte layout,
source/session fencing, most compatibility fields, finite buffer pressure,
connection reuse, RNG collisions, and exact microsecond time. The source
differential covers the broader fields and exact timing. The
[P2P oracle](oracle-p2p.md) covers gameplay and logical packet delivery.

## Fair-delivery runtime witness

`tests/unit/test_peer_session.gd::handshake_fair_delivery` exercises two actual
encoded `FortressPeerSession` handshakes with a fixed 1,000 µs tick and 1,000 µs
retry interval, two roundtrips and disabled lifecycle controls. A deterministic
bounded transport drops the first request on each link, duplicates the first
reply on each link, and delays the first retry so a later retry arrives first;
the case asserts that loss, duplication and reordering all occurred, and that
their counts and the poll-driven retries stayed within the retry bound. The matching configuration reaches `running`
with progress and completion events and no diagnostic failure. The mismatching
configuration (peer fps 60 versus 61) never reaches `running`; both peers
terminate with one oriented `incompatible` event each, `reason`
`{field: fps, ours: 60, theirs: 61}` mirrored for the other peer, and retained
`{kind: incompatible, field: fps, peer_index: 0}` diagnostics. Late packets
return `TERMINATED`, later polls are refused, and the mismatch remains sticky.
The case passed 216 assertions per repetition in two runs on Godot 4.3 and
4.7.2 at seed 1701.

`formal_controls.py` also executes the pinned positive fair-delivery model
`specs/tla/SyncHandshakeV1Mismatch.cfg` against `SyncHandshakeV1.tla` with the
verified TLC jar in its own output and metadir directory. TLC exited 0 with
`Model checking completed. No error has been found.`, 8,508 generated states,
4,320 distinct states and zero queued states. The receipt's `positive_models`
row records the verdict, exit code, distinct state count and config, module and
transcript digests.

These checks cover the pinned positive configuration and a bounded deterministic
runtime schedule. They do not establish a fair-liveness refinement of the Godot
implementation, arbitrary transport fairness, whole-protocol safety or release
coverage; those obligations remain deferred.

## Upstream default trace-contract manifest

The handshake gate also executes the pinned upstream
`scripts/verification/verify-sync-handshake-traces.py` in its default-manifest
mode, with no positional trace paths:

```sh
python3 <pinned>/scripts/verification/verify-sync-handshake-traces.py --jar <verified-tla2tools-1.8.0.jar> --verbose
```

This runs the checker's complete default contract: the four checked-in source
fixtures (`matching`, `mismatch`, `timeout`, `duplicate-reply-decrement`) and,
through the pinned feature-gated Rust producer
(`cargo test --test simulation --features trace-validation
simulation::trace_validation::export_runtime_handshake_traces_for_tlc -- --exact --nocapture`),
four ephemeral SimNet runtime traces (`runtime-matching`,
`runtime-mismatch`, `runtime-timeout`, `runtime-duplicate-reply-decrement`).
The producer runs through `rust_environment()` with the pinned Rust toolchain,
the shared cache target directory and `CARGO_TERM_COLOR=never`; a `--offline`
handshake run also sets `CARGO_NET_OFFLINE=true`. Before the checker,
`handshake_formal.py::prepare_source_trace_test_target` runs
`cargo +<pin> test --test simulation --features trace-validation --no-run
--locked --manifest-path <upstream>/Cargo.toml` from the pinned upstream
working directory through `owned_process.run_split` so its `.cargo` linker and
rustflags configuration matches the checker and the exact pinned upstream
test-target crate closure/artifact is cached; its output is retained as
`source-trace-build.log`. Online runs fetch and build missing
crates, while offline runs fail closed unless the cache is complete. The
checker also runs through `owned_process.run_split`; a timeout terminates the
checker and its Cargo/TLC descendants before the diagnostic log is retained. The checker must exit zero
with empty stderr, no tool/parse/timeout markers, and exactly eight recognized
`PASS` verdicts: `matching`/`mismatch`/`timeout` accepted with 18/4/4 rows,
`runtime-matching`/`runtime-mismatch`/`runtime-timeout` accepted with 17/7/6
rows, and `duplicate-reply-decrement`/`runtime-duplicate-reply-decrement`
rejected as required with 18/17 rows. Missing, duplicate, malformed, renamed or
re-dispositioned verdicts and wrong row counts fail the gate. Per-case
durations are parsed and recorded but never gated because host load varies.
The combined stdout/stderr transcript is retained as
`source-trace-contract.log`.

Before execution the entire pinned upstream tree is inventoried by SHA-256 and
checked again afterwards, so the checker or cargo cannot mutate the source
fixtures, checker, models or any other pinned byte (including a leftover TLA
scratch file). The formal receipt preserves its existing keys and adds
`source_trace_contract`: the manifest marker, checker name/digest, each source
fixture's filename, trace name, expected disposition and digest, model digests,
the eight bound verdict rows with parsed durations, the checker and build log
names/digests, and the upstream tree inventory digest.

This closes only the pinned trace-contract manifest execution. Source fixtures
remain hand-authored bounded rows and runtime traces are produced ephemerally
by the test-only feature-gated SimNet driver; neither is shipped runtime
behavior. Acceptance is limited to the two-field, two-roundtrip,
three-request-identity bounded `SyncHandshakeV1`/`SyncHandshakeV1Trace` model
and the documented projection limits above—not gameplay, transport, byte
layout, configuration fields outside the model, or any refinement beyond the
checker's own claims.
