# Retrospective for spectator admission and relay evidence

Main Gate 46787886447 and Devcontainer Verify 46787886311 passed at
`eab460c4`. The authenticated open PR inventory was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| Each receive observer can lose a different part of its history. | A WebSocket ring with one omitted message shared an expiry record with complete raw, SDK, and native rings. Review also reproduced false retention with no observed socket and with a negative anchor time. | Require one observed socket, a valid exact message before expiry, and a loss-free sample after expiry. Keep positive observations from partial captures. [Browser test evidence](../skills/testing/references/browser-integration.md) |
| A stalled direction can coexist with an active message handler. | The archived Chromium page handled 31 other messages after the first affected TLS reads. The final callback followed those reads by at least 1,077.580 ms. Blink was absent from the archived instrumentation. | Record the bounded activity on that page and preserve unknown carrier origins. [Native relay evidence](../../docs/native-backend-migration.md) |
| Admission overlap changed wall and CPU time differently across hosts. | Both widths passed six verdicts per pin. The local 4.7.2 pair was slower. Two matched hosted comparisons saved 126 and 119 seconds of summed job time. CPU rose in the second comparison. | Keep separate cell exports and browser lifetimes. Choose the hosted schedule from repeated runner measurements and track the uncovered preparation time in #634. [Qualification timings](../../docs/reference/jobs.md) |

The browser evidence guide now requires loss accounting per observer. The
timing guide describes the lane receipts and replaces the old serial-only
description. The existing issues track the next natural trace and the
full-workflow cost and latency targets.

Outcome is `findings-acted`.
