# Diagnose wide mixed-browser relay failures

## Evidence

The [x64 Nightly](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47603103802)
ran on `d117ac53c300b792c08c0cebe45604dc40c60253`. The Godot
[4.3 ZIP](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47603103802/artifacts/15967803994)
and [4.7.2 ZIP](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47603103802/artifacts/15967743750)
matched their GitHub SHA-256 metadata. The browser child returned
`passed: true` in both room logs. The Python verifier rejected both.

- Godot 4.3 had no scheduled fault. In the first sampled phase, slot 0 had
  a private carrier from slot 6, and slot 6 listed slot 0 as an active relay
  peer. Slot 5 also listed active relay peers in that phase. The verifier
  visits browser index 0 first and rejects its later snapshot, which shows
  active relay from slots 6 and 7 to slot 4.
- Godot 4.7.2 started with empty relay observations. The scheduled channel
  loss targeted slots 3 and 2, with slot 3 receiving. During the fault,
  slot 2 still listed only slot 3 as its active relay peer. It also received
  private carriers from slots 0 and 7 and recorded six out-of-pair relay
  peers in its cumulative history.
- The samples group observations by phase. Browser-local clock values and
  the verifier's browser iteration order cannot establish a global order
  for the underlying route transitions.

The [launcher](../../scripts/reference/online_example_probe.py) writes the
browser room log before validating it. Extract the matching room log from
`online-wide-mixed-browser/` and replay through `validate_wide_mesh` with
count 8 and the original role (`healthy` or `chromium`). The control run
used a passing eight-seat healthy room and four-seat Chromium receiver
room from the same 4.7.2 archive.

Before the change, both failing receipts returned only
`wide mesh fallback changed an unaffected route`. The same receipts now
include `after slot 4: relay_peers=[6, 7] expected=[]` and
`during slot 2: relay=[0, 3, 7] expected=[3]`, respectively. The passing
rooms retained 375 and 686 canonical comparisons and rejected all 6 and 20
of their existing controls.

## Action and pruning

The assertion keeps its original comparisons and reports every violated
relay field in the first rejected browser sample. It translates carrier
keys and route UUIDs through the same roster. The
[harness note](../knowledge/harness-tooling.md) replaces its general verdict
reminder with the concrete archive replay procedure and the limit on event
ordering.

[Issue #685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685)
continues to track x64 qualification. The observations identify affected
pairs and phases. Establishing the first transition and its trigger
requires a time-ordered route trace in a reproducing room.
