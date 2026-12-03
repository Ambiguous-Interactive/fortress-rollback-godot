# Retrospective for mesh startup and private relay

[Main Gate 47060938334](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47060938334)
passed at `05c042bf`. GitHub returned zero open pull requests.

| Observation | Evidence and action |
| --- | --- |
| An accepted mesh plan can have no engine multiplayer peer. | The headless `missing_multiplayer_peer` case observed `starting` at exact grace equality where it expected `playing`. The repaired case confirmed over relay before making direct available. The [networking skill](../skills/networking-transport/SKILL.md) records the startup boundary. |
| Some fallback plans can keep the SDK listener attached. | The `explicit_fallback_replan` control observed `failed` on the first fresh mesh plan. The pinned SDK clears direct links for a known non-WebRTC transport. The adapter now keeps its listener for that case and still fences every unsupported WebRTC plan. |
| A recipe for private fixed-plan relay can leave a mixed match on broadcast. | The `addressed_replans` control expected one send after a fresh mesh plan and observed zero. The new path keeps the owned envelope and checks the current plan before sending. In the four-seat 4.3 export, both affected peers received new original inputs with the private carrier prefix `01 85`. |
| Incomplete addressability and invalid authority need different outcomes. | Fresh review showed that an overlong recipient list returned no epoch evidence. The regression now rejects malformed metadata and a known epoch change in a valid partial list. Both controls prove that neither SDK send method receives the retained envelope. |
| A final lifetime check can invalidate earlier send checks. | CodeRabbit identified a second callback-capable gate after the relay checked its socket and budget. The `addressed_reentry` case recorded a smaller budget inside the attempted SDK send. Removing that gate preserves the first send and holds the next frame under the new limit. |

The [relay guide](../../docs/signalfish-relay.md#configure-the-sdk-and-relay)
replaces the fixed-plan-only description. The plan links to the shipped server
promotion operation as a remaining Godot compatibility gate. It leaves the
in-place ICE restart and wider release qualification open.

Outcome is `findings-acted`.
