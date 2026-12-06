# Verify raw link event coverage

The existing peer case checked the number of resume events and renewed
expiry. It discarded the public interruption event. The endpoint timer
test checked the warning margin before the session attached the remote ID.
Neither assertion covered the complete payload after public translation.

The [raw link event audit](../../docs/reference/INVENTORY.md#raw-link-interruption-and-resume)
now binds the public drain to the pinned Rust dispatcher. Its regression
uses a 475 ms warning threshold so the expected 1,525 ms margin differs
from the default and from the time left at the poll. A scratch control
removed just the published margin. The test exited 1 at
`public interruption keeps remote identity and warning margin`.

The [harness tooling note](../knowledge/harness-tooling.md) now calls for
checking raw payloads at the public drain. The older distinction between
projected and raw events needed that concrete verification step. The
existing timer, overflow, and installed native mappings still protect
their respective contracts.
