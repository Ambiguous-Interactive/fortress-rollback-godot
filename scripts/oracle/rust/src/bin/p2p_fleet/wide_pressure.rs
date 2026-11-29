//! Fixed wide-input qualification using the pinned fabric's byte accounting.

use super::{index, BandwidthProfile, Payload, SimNet, VisitPlan, MAX_BANDWIDTH_BYTES};
use crate::sim_net::{LinkPolicy, SimBandwidthState, SimNetStats};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::net::SocketAddr;

const PLAYERS: usize = 8;
const STEP_US: u64 = 16_000;
const WINDOW: usize = 8;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct WideRequest {
    wide_pressure: Geometry,
    shaped: bool,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Geometry {
    step_us: u64,
    steps: u32,
    start_step: u32,
    heal_step: u32,
    recovery_steps: u32,
    delays: [u8; PLAYERS],
    bandwidth: BandwidthProfile,
}

impl WideRequest {
    pub(super) fn plan(&self) -> Result<VisitPlan<'static>, String> {
        let p = &self.wide_pressure;
        let link = p.bandwidth;
        if p.step_us != STEP_US
            || p.start_step <= 128
            || p.heal_step <= p.start_step || p.heal_step >= p.steps
            || p.steps > 160
            || !(1..p.steps - p.heal_step).contains(&p.recovery_steps)
            || p.delays.iter().any(|delay| *delay > 2)
            || link.from >= PLAYERS || link.to >= PLAYERS || link.from == link.to
            || link.policy.rate_bytes_per_second == 0
            || !(1..=MAX_BANDWIDTH_BYTES).contains(&link.policy.burst_bytes)
            || !(1..=MAX_BANDWIDTH_BYTES).contains(&link.policy.queue_capacity_bytes)
        {
            return Err("wide pressure geometry bounds".into());
        }
        // Only the declared test direction ever departs from the default clean fabric.
        Ok(VisitPlan {
            players: PLAYERS,
            steps: p.steps,
            step_us: STEP_US,
            link_seed: super::SEED,
            links: &[],
            events: &[],
        })
    }

    pub(super) fn scenario(&self) -> Value {
        json!({"format":1, "players":PLAYERS, "input_delay":0, "input_width":64,
               "delays":self.wide_pressure.delays, "max_prediction":WINDOW, "operations":[],
               "lifecycle":{"quality_us":100000000,"keepalive_us":100000000,"notify_us":500000,"timeout_us":2000000,
                            "checksum_interval":0,"divergent_peer":-1}})
    }
}

pub(super) fn sample_bytes(frame: u32, peer: usize) -> String {
    let mut state = frame * 31 + peer as u32 * 7 + 1;
    let mut bytes = [0; 64];
    for lane in bytes.chunks_exact_mut(4) {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        lane.copy_from_slice(&state.to_le_bytes());
    }
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

pub(super) struct Pressure {
    request: WideRequest,
    start: Option<Value>,
    heal: Option<Value>,
    queue_at_heal: SimBandwidthState,
    counters: SimNetStats,
    dispositions: Vec<Value>,
}

impl Pressure {
    pub(super) fn new(request: WideRequest) -> Self {
        Self { request, start: None, heal: None, queue_at_heal: SimBandwidthState::default(),
               counters: SimNetStats::default(), dispositions: Vec::new() }
    }

    fn link(&self, addresses: &[SocketAddr]) -> (SocketAddr, SocketAddr) {
        let profile = self.request.wide_pressure.bandwidth;
        (addresses[profile.from], addresses[profile.to])
    }

    pub(super) fn at_step(&mut self, mesh: &SimNet<Payload>, addresses: &[SocketAddr], step: u32, operation: usize, now_us: u64) {
        let profile = &self.request.wide_pressure;
        let link = self.link(addresses);
        if step == profile.start_step {
            let mut policy = LinkPolicy::clean();
            if self.request.shaped {
                policy.bandwidth = Some(profile.bandwidth.policy);
            }
            mesh.set_link(link.0, link.1, policy);
            self.start = Some(json!({"operation":operation, "now_us":now_us}));
        } else if step == profile.heal_step {
            self.queue_at_heal = mesh.bandwidth_states()[&link];
            mesh.set_link(link.0, link.1, LinkPolicy::clean());
            self.heal = Some(json!({"operation":operation, "now_us":now_us}));
        }
    }

    pub(super) fn observe_send(&mut self, mesh: &SimNet<Payload>, addresses: &[SocketAddr],
                               record: &Value, packet: usize, from: usize, to: usize, bytes: usize) -> Result<(), String> {
        if !self.request.shaped || self.start.is_none() {
            return Ok(());
        }
        let after = mesh.stats();
        let link = self.link(addresses);
        let (disposition, delay) = if after.bandwidth_queued_datagrams > self.counters.bandwidth_queued_datagrams {
            ("queued", Some(mesh.bandwidth_states()[&link].drain_delay_ns))
        } else if after.bandwidth_tail_drops > self.counters.bandwidth_tail_drops {
            ("tail_drop", None)
        } else {
            return Ok(());
        };
        if (addresses[from], addresses[to]) != link {
            return Err("wide pressure affected unexpected route".into());
        }
        self.counters = after;
        self.dispositions.push(json!({"packet":packet, "producer":index(&record["index"])?, "bytes":bytes,
                                     "disposition":disposition, "departure_delay_ns":delay}));
        Ok(())
    }

    pub(super) fn receipt(self, mesh: &SimNet<Payload>, addresses: &[SocketAddr]) -> Value {
        let link = self.link(addresses);
        let stats = mesh.stats();
        json!({"profile":self.request.wide_pressure, "shaped":self.request.shaped, "start":self.start, "heal":self.heal,
               "link":mesh.link_stats()[&link], "queue_at_heal":self.queue_at_heal, "queue_at_end":mesh.bandwidth_states()[&link],
               "dispositions":self.dispositions, "bandwidth_unexpected_drops":
               [stats.bandwidth_oversize_drops, stats.bandwidth_reservation_cap_drops, stats.bandwidth_time_overflow_drops]})
    }
}
