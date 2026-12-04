# Retrospective for live recovery and replay startup

Main `a79a4a81` passed Gate 47251439817 and Devcontainer Verify 47251439765.
GitHub listed 54 open issues and zero open PRs. The release inventory showed
the deferred P2P event and frame scope and 705 additional results omitted.
The inventory gate still blocks the release dependencies of the older issues.

| Observation | Evidence and action |
| --- | --- |
| A queued replay finish can run before peer synchronization. | The two-peer online diagnostics suite returned NOT_SYNCHRONIZED (21) instead of a pending capture (3). Both peers lost their intended zero-frame download. After the fix, Godot 4.3 and 4.7.2 each passed seven cases twice at seed 1701. Each early-finish peer completed the real rollback handshake, advanced no local input frames and exported a version-6 checksum at frame zero. |
| The replay cancellation diagnostic already has a compatibility contract. | A proposed change reported restore target 6. The full Gate's two fresh runs required committed frames 8 and 12. The proposed change and its dispatcher refactor were reverted. The rollback skill already records the committed boundary. |
| Physical socket pressure can stop the relay queue while the caller still accepts every batch. | The prior witness recorded zero caller refusals. The opt-in relay witness observed 32 on Godot 4.3 and 40 on 4.7.2. Both retained the suffix of a larger drain and matched the accepted wire sends. The two editor runs compared 2,128 canonical states and rejected 12 receipt mutations. |
| A healing bound depends on retry and receipt gossip timing. | The first sustained run's 12-tick bound failed during ordinary retry. The revised 36-tick interval accounts for retry, reordering, confirmation gossip and advancement. The [profile guide](../../docs/reference/p2p-profiles.md) states the delivery premise and independent per-peer checks. |
| An endpoint timeout needs source attribution in the TURN control. | The first draft accepted any expired clock on a selected seat. The validator binds the clock to the opposite selected endpoint and rejects a receipt that attributes expiry to an unaffected endpoint. |

The [rollback skill](../skills/rollback-fundamentals/SKILL.md) records when a
queued final capture may run. The existing replay cancellation guidance
remains the source for the diagnostic contract. The [online guide](../../docs/online-example.md)
and [P2P profiles](../../docs/reference/p2p-profiles.md) contain reproduction
commands and evidence limits.

Outcome is `findings-acted`.
