# Retrospective for live routing plan changes

This session added live plan rebinding, wide replay and fallback receive
admission. The runtime and acceptance changes span the online scenes,
SignalFish adapters and their native and browser witnesses.

Main began at `1e478ba5`. Gate 47012599701 and Devcontainer Verify 47012599601
passed. No pull request needed to be carried forward.

| Observation | Evidence and action |
| --- | --- |
| Detaching the SDK on a real relay plan also removes its next plan listener. | The `live_replan` baseline failed in both fresh processes. Each peer confirmed beyond frame 20 and then entered `failed`, sent zero direct packets, and confirmed no new input after the mesh plan. Keep the opted-in listener attached and let the SDK retire direct links. |
| A source-compatible default argument can still break a GDScript override. | `make gate` reported mismatched `freeze()` signatures in two lifecycle suites. Configure the match before freeze and preserve the original virtual signature. |
| Releasing signaling immediately after seeing the revision can hide a confirmation stall. | Fresh adversarial review found that gap. The revised witness requires twelve more confirmed frames while outgoing mesh signaling stays held. It compares original relay inputs and canonical states during the hold. |
| Either endpoint can see the remote channel close before its own SDK handles the new plan. | In the first 4.3 browser run, both callbacks received the captured input while live and neither received it after retirement. Only one endpoint saw its local handler detach while the channel was open. The validator now proves each callback is cleared before replay and requires all observed channels and peer connections to close. |
| The pinned server preserves the topology of a finalized room. | The [qualification guide](../../docs/signalfish-fallback.md#live-routing-plan-changes) distinguishes controlled relay plans consumed by the real client from the server's actual mesh plan. The server-originated topology transition stays in #38 and #75. |

The second browser wave ran both pinned tools with `--online-replans --offline`
and printed `{"passed": true, "engines": ["4.3", "4.7.2"], "runs": 2}`.
It compared 698 and 703 canonical states respectively. On 4.3 the peers
confirmed frames 44 and 46 while signaling was held. On 4.7.2 they confirmed
45 and 47. Each peer then received original direct input and confirmed beyond
frame 125. The final relay stages advanced past frame 150 with the original
room and rollback identity. Four signaling sockets, eight peer connections
including constructor handles, and twelve data channels closed.

## Replay and relay follow-through

The original replay-viewer test refused every valid 3–8-seat recording with
no engine errors. The production import now derives snapshots, filters and
drawing from the recorded roster. The same versioned format keeps its original
input and checksum coverage. The Playwright file chooser exercised the actual
viewer after downloading from an eight-seat match.

The relay-pressure test exposed a separate admission gap. The playing GDScript
mesh profile admitted 129 addressed frames into a 128-frame relay queue before
service. The guard now follows the active SDK socket. The green control
retains the exact final envelope, restores a preinstalled hook, and delivers
all 129 frames once and in order.

Editing the replay scene and test invalidated two reviewed file-reader
fingerprints. The selector reported `unresolved_resource` for a docs-only
change. File-access call sites and paths remained the same. Refreshing both
hashes restored all eight dependency-selector tests.

## Candidate evidence

The [pinned browser launcher](../../docs/online-example.md#verification) ran
`--online-example --offline` and `--relay-reconnect --offline`.
Each printed `{"passed": true, "engines": ["4.3", "4.7.2"], "runs": 2}`.

| Receipt | Observations | SHA-256 |
| --- | --- | --- |
| `online-example.json` | Five ordinary lifecycle rooms per engine, plus the replan case and corruption control. Replans compared 735 and 725 canonical states and rejected four altered receipts per engine. | `a60b6b5372706a5d51ba47a9a1fffb32b619157571951fb17e06f833b3c4ebcd` |
| `online-relay-reconnect.json` | Six 2/4/8-seat cells. The eight-seat recordings contained 38 and 36 rows. The viewers rendered all eight seats and verified each final checksum. | `0d1977c4265406fd192c2ade5a3f50cc23456f40552647bc38f8f9f46bb38cb4` |

`make gate` returned `passed: true` with 921 unit cases per fresh process.
`make test-reference` returned `Parallel unittest: 54 files, 0 failed`.
`make lint-source` checked 738 files with zero violations at 180 columns.

[SignalFish server #1889](https://github.com/Ambiguous-Interactive/signal-fish-server/issues/1889)
tracks a server-issued promotion of a finalized relay room on its original sockets.

The [relay guide](../../docs/signalfish-relay.md#configure-the-sdk-and-relay)
now describes the hook by socket capability. The earlier held-offer guidance
still applies to initial mesh startup. The live replan witness covers a later
change in plan authority.

Hosted review found that the generation fence omitted the addressed recipient
map. The `addressed_fences` regression reproduced acceptance after a recipient
epoch changed or the complete map shrank. The repair compares the validated map
as part of plan authority. Reordered equivalent entries keep the revision, and
a changed map under the same generation latches restart even after the original
plan returns.

The reviewed repair passed `make gate` with 921 cases in each fresh process.
The `--online-replans --offline` repeat passed Godot 4.3 and 4.7.2 and compared
617 and 590 canonical states. The receipt SHA-256 is
`e38904de47524a93d820a916e00fbf9bfc33d0a8aee05e4606627fb2086e88cc`.

The second review reproduced an addressed binding that would accept a replan
setup and fail on its first revision change. Setup now refuses that binding up
front. The same test accepts the plan-independent relay path and confirms
private delivery still works with a fixed plan. The earlier browser verdict
also accepted a frontier 1,000 frames beyond the recorded input list. The
revised receipt checks every frontier and proves new confirmation after the
actual retirement boundary. A receipt-name control preserves the full online
receipt when a focused replan invocation fails.

Outcome is `findings-acted`.
