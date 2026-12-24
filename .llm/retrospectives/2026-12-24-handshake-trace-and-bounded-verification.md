# Retrospective: 2026-12-24 handshake trace and bounded verification evidence

## Work Under Review

- Scope: PR #807 (`Add bounded verification and handshake evidence`) adds pinned
  handshake trace-contract execution, a bounded deterministic soak, a four-peer
  mixed-transport mesh and an arbitrary-byte codec corpus. It updates the
  parity ledger, inventory and protocol/lifecycle/handshake docs without
  changing shipped runtime behavior.
- Issues addressed: #20/#13 handshake trace-contract evidence, #30/#34/#13
  codec/mesh evidence, #24/#34/#43 bounded soak and #44 launch-queue
  reconciliation.
- Trigger: large test/tooling change with repeated adversarial review rounds.
- Evidence base: `make gate` exit 0 (both-pin compile and 150 unit suites),
  `make test-oracle` 31/31, `make test-reference` 57/57, both-pin offline
  handshake receipts `passed=true` with eight verdict rows and clean tree,
  focused cases `bounded_soak` 525, `mixed_transport_mesh` 13,437 and
  `arbitrary_bytes` 3,637 assertions per repetition on Godot 4.3 and 4.7.2,
  and `inventory.py` verified 741 files/401 families with 49 deferred decisions.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Global state checks let unrelated traffic satisfy fault assertions. The mixed mesh now records frames withheld on each faulted link and checks pending rollback immediately before and after each delivery on that link; held packets keep their send-time datagram sequence and duplicate copies share one datagram sequence. | test technique (fixed) | Session 806 review findings `5048663037`, `5048774543`, `5048991301`, `5048909452`; fixed in `a787055b`, `f36857a0`, `26f42e58`, `82a1b288`. |
| 2 | Resource bounds checked after drains or with indistinguishable pressure entries can pass when production caps disappear. The soak samples before draining, observes during-gameplay snapshot slots/payloads, asserts the outbox peak, and fills caps with distinguishable entries that preserve exact queued order on refusal. | test technique (fixed) | Findings `5048663044`, `5048774560`, `5048991314`, `5049039253`; fixed in `a787055b`, `f36857a0`, `82a1b288`, `cfc51230`; 525 assertions per repetition. |
| 3 | First-N sample selection and unchecked callbacks hide missing admission coverage. The codec splits raw and malformed-input endpoint sample categories, requires supported-version malformed INPUT envelopes, and asserts sink call counts are unchanged on every refusal. | test technique (fixed) | Findings `5048425016`, `5048663052`, `5048909440`, `5048909446`; fixed in `02f388d1`, `a787055b`, `26f42e58`; 3,637 assertions per repetition. |
| 4 | Receipt and ledger claims outran retained artifacts or changed unrelated review evidence. Formal wrappers now resolve relative upstream/jar paths before changing cwd, receipts bind verdict rows/logs/tree digests and do not claim ephemeral runtime traces, and unrelated ledger review anchors were restored. | evidence integrity (fixed) | Findings `5048774570`, `5048849899`, `5049039240`; fixed in `0f0161da`, `f36857a0`, `cfc51230`; 32 oracle tests pass. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded reusable evidence rules for pre-drain sampling, direct fault attribution, distinguishable pressure entries, and path resolution before cwd changes. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`, `make test-llm`. |
| 2 | Added relative-path formal invocation test and split endpoint sample categories with sink-call assertions. | `scripts/oracle/test_handshake_trace_contract.py`, `tests/unit/test_protocol_codec.gd`, `tests/unit/test_peer_session.gd` | `PYTHONPATH=scripts/oracle python3 -m unittest test_handshake test_handshake_trace_contract -q`; focused runs on both pins. |
| 3 | Corrected ledger rationales, evidence pointers and inventory counts. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `inventory.py --ledger docs/reference/parity-ledger.json`; `make test-reference`. |

## Prune Ledger

- Retired: stale fetch/prefetch wording and the raw runtime-trace receipt
  claim; ephemeral traces are documented as deleted by the checker.
- Merged: duplicated Session 806 ledger paragraphs collapsed to one rationale
  per decision/scope; unrelated review anchors restored to `main`.
- Verify on touch: `make gate`, `make test-oracle`, `make test-reference`,
  `inventory.py --ledger docs/reference/parity-ledger.json`, `make lint-llm`.

## Outcome

- State: findings-acted.
- Follow-ups: 49 explicit deferred families remain under #24/#43/#13; the
  exact 4,000,000-frame soak, 16,384-step Rust schedule, fair-liveness
  companions and trace-hash parity stay open. External Bugbot coverage remains
  unavailable and CodeRabbit coverage was skipped on late heads; both are
  recorded as unavailable, not clean.
