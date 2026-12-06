# Capture the first wide-mesh relay activation

The archived x64 phase samples identify affected peers without recording the
reason for their route changes. The eight-seat mixed-browser witness now
records the first relay activation per direction and the first activation
after observed direct gameplay. The existing route and input checks still
judge the room. The browser publishes the trace in phase receipts and in
the diagnostics it reads before cleanup.

An ARM64 Godot 4.3 healthy reproduction exited 1 with
`after slot 1: relay_peers=[6] expected=[]`. The candidate trace recorded
receive silence on an open gameplay channel from local slot 6 to remote
slot 1. Its last direct receive was 1,241,421 µs before activation, beyond
the 1,200,000 µs limit. Slot 1 observed the reciprocal activation after
605,459 µs of direct silence and with a later accepted relay receive.
Those are two local decisions. Claiming a room-wide first requires comparing
clocks across the two browsers. High Resolution Time §4 describes the page
origin as an estimate and allows timestamps to be coarsened.
https://www.w3.org/TR/hr-time-3/#sec-time-origin

Fresh review found that an initial relay selection could occupy the first
record before any direct gameplay. The Node control now delivers gameplay
through the channel listener, records a fault with the same clock reading
as the activations, and checks the separately retained post-direct record.
The review also caught a reset path that cleared events while keeping
the previous channel. The final trace shares the page lifetime with the
gameplay channel inventory. Each room creates fresh contexts and pages.

The [harness note](../knowledge/harness-tooling.md) replaces the general
phase-order reminder with the rule for interpreting live route evidence.
[Issue #685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685)
retains the original hosted x64 acceptance on both Godot pins.
