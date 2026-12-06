# Verify public peer synchronization events

The endpoint test checked progress event kinds before the session attached
the remote ID. The installed native driver test saw waiting and completion.
The [public case](../../docs/reference/INVENTORY.md#raw-peer-synchronization-events)
compares ordered dictionaries on both peers after a lost request in each
direction. The retry makes the first request count 2 while the first reply
count is 1. Starting at 100 ms makes elapsed time differ from clock time.

The first fixture run returned `INVALID_ARGUMENT` on retry. The public
peer API needs a fresh token for each new synchronization request. Passing
distinct tokens on retry and reply let both Godot pins complete the
roundtrips. Dropping only `total_requests_sent` at public translation made
both pins exit 1 at the public progress and payload assertions. A fresh
review found that a final drain alone could accept progress held until
completion. The case now drains the first event while still synchronizing
and compares the remaining events in order at completion.

The [harness note](../knowledge/harness-tooling.md) now tells authors to make
related payload values distinct at the public boundary. This replaces the
more general warning about dropped fields and retains the interruption case
as a second example.

The reference test `test_selected_suite_declarations_match_inventory`
flagged the new case in the Godot declaration. Adding the case to the
existing ownership receipt inventory keeps the declaration and native/Web
receipts in agreement. The testing skill already names that inventory.

The first scoped coverage bundle rejected the dispatcher match-arm lines
as source markers. `inventory.py --ledger` reproduced the rejection
before starting any engine or model work. It verified 741 files and 401
source families after the scope used the discovered dispatcher declaration.
The harness note now records that preflight and keeps the exact match-arm
links in the audit prose.
