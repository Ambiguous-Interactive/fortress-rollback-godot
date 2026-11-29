//! Translate one pinned network-only fleet schedule with the upstream fabric.
#![forbid(unsafe_code)]

#[path = "p2p.rs"]
#[allow(dead_code)]
mod p2p;
// These two modules implement the pinned fixture's own generator and fabric.
#[path = "../../../../../.cache/reference/fortress-rollback-25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/common/sim_net.rs"]
pub(crate) mod sim_net;
mod common {
    pub(crate) use crate::sim_net;
}
#[path = "../../../../../.cache/reference/fortress-rollback-25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/simulation/harness/schedule.rs"]
#[allow(unused_imports, unexpected_cfgs)]
mod schedule;
#[path = "p2p_fleet/wide_pressure.rs"]
mod wide_pressure;
use p2p::SentPacket;
use schedule::{Schedule, ScheduleEvent, SimConfig};
use sim_net::{BandwidthPolicy, LinkPolicy, SimBandwidthState, SimNet, SimPayloadMetadata, SimSocket, MAX_BANDWIDTH_BYTES};
use wide_pressure::{Pressure, WideRequest};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    io::{self, Read},
    net::SocketAddr,
    sync::{atomic::{AtomicU64, Ordering}, Arc},
    time::Duration,
};

const PLAYERS: usize = 2;
const SEED: u64 = 3;

fn source_schedule(value: Value) -> Result<Schedule, String> {
    let events = value["events"].as_array().ok_or("fleet event inventory")?;
    for (index, event) in events.iter().enumerate() {
        match &event[1] {
            Value::String(kind) if kind == "HealAll" => {}
            Value::Object(body) if body.len() == 1 && body.contains_key("Block") => {}
            _ => return Err(format!("fleet event {index}: unsupported {}", event[1])),
        }
        serde_json::from_value::<(u32, ScheduleEvent)>(event.clone())
            .map_err(|error| format!("fleet event {index}: {error}"))?;
    }
    let observed = serde_json::from_value::<Schedule>(value).map_err(|error| error.to_string())?;
    schedule::validate_schedule(&observed).map_err(|error| error.to_string())?;
    if observed != schedule::generate(SEED, SimConfig::smoke(PLAYERS)) {
        return Err("retained schedule differs from pinned two-player smoke seed 3".into());
    }
    Ok(observed)
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct BandwidthProfile {
    from: usize,
    to: usize,
    policy: BandwidthPolicy,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ShapedSchedule {
    schedule: Value,
    bandwidth: BandwidthProfile,
}

#[derive(Clone, Copy)]
struct Payload {
    id: usize,
    metadata: SimPayloadMetadata,
}

struct VisitPlan<'a> {
    players: usize,
    steps: u32,
    step_us: u64,
    link_seed: u64,
    links: &'a [(usize, usize, LinkPolicy)],
    events: &'a [(u32, ScheduleEvent)],
}

#[derive(Clone, Default)]
struct LocalInput {
    frame: u32,
    staged: Option<u32>,
}

struct Fleet<'a> {
    plan: VisitPlan<'a>,
    now: Arc<AtomicU64>,
    mesh: SimNet<Payload>,
    addresses: Vec<SocketAddr>,
    sockets: Vec<SimSocket<Payload>>,
    visit: usize,
    due: VecDeque<usize>,
    visited: bool,
    next_event: usize,
    decisions: Vec<Value>,
    local_inputs: Vec<LocalInput>,
    bandwidth: Option<BandwidthProfile>,
    queue_at_heal: Option<SimBandwidthState>,
    wide: Option<Pressure>,
}

impl<'a> Fleet<'a> {
    fn new(plan: VisitPlan<'a>, bandwidth: Option<BandwidthProfile>, wide: Option<WideRequest>) -> Self {
        let now = Arc::new(AtomicU64::new(0));
        let time = now.clone();
        let origin = web_time::Instant::now();
        let mesh = SimNet::new_size_aware(plan.link_seed, Arc::new(move || {
            origin + Duration::from_micros(time.load(Ordering::Relaxed))
        }), |payload: &Payload| payload.metadata);
        let count = plan.players;
        let addresses: Vec<SocketAddr> = (0..count).map(|peer| ([127, 0, 0, 1], 20_001 + peer as u16).into()).collect();
        let sockets = addresses.iter().map(|address| mesh.attach(*address)).collect();
        for (from, to, policy) in plan.links {
            let mut policy = policy.clone();
            if let Some(profile) = bandwidth.filter(|profile| (profile.from, profile.to) == (*from, *to)) {
                policy.bandwidth = Some(profile.policy);
            }
            mesh.set_link(addresses[*from], addresses[*to], policy);
        }
        Self { plan, now, mesh, addresses, sockets, visit: 0, due: VecDeque::new(),
               visited: false, next_event: 0, decisions: Vec::new(), local_inputs: vec![LocalInput::default(); count], bandwidth, queue_at_heal: None,
               wide: wide.map(Pressure::new) }
    }

    fn next(&mut self, records: &[Value], packets: &[Value], sent: &[SentPacket]) -> Result<Option<Value>, String> {
        if let Some(record) = records.last() {
            let peer = index(&record["peer"])?;
            if record["frame_after"] != record["frame_before"] {
                let frame = index(&record["frame_after"])?;
                self.local_inputs[peer] = LocalInput { frame: frame as u32, staged: None };
            }
            for outgoing in record["outgoing"].as_array().ok_or("fleet outgoing inventory")? {
                let id = index(outgoing)?;
                let packet = &packets[id];
                let (from, to, message) = &sent[id];
                let metadata = SimPayloadMetadata {
                    encoded_len: p2p::packet_wire_bytes(message)?,
                    is_input: packet["semantic"]["kind"] == "input",
                };
                self.sockets[*from].send_payload(self.addresses[*to], Payload { id, metadata });
                if let Some(wide) = &mut self.wide {
                    wide.observe_send(&self.mesh, &self.addresses, record, id, *from, *to, metadata.encoded_len)?;
                }
            }
        }
        let players = self.plan.players;
        let step = (self.visit / players) as u32;
        if step == self.plan.steps {
            return Ok(None);
        }
        let peer = self.visit % players;
        let now = u64::from(step) * self.plan.step_us;
        self.now.store(now, Ordering::Relaxed);
        if !self.visited {
            if peer == 0 {
                if let Some(wide) = &mut self.wide {
                    wide.at_step(&self.mesh, &self.addresses, step, records.len(), now);
                }
            }
            while let Some((at, event)) = self.plan.events.get(self.next_event) {
                if *at != step {
                    break;
                }
                match event {
                    ScheduleEvent::Block { from, to, blocked } =>
                        self.mesh.set_blocked(self.addresses[*from], self.addresses[*to], *blocked),
                    ScheduleEvent::HealAll => {
                        self.mesh.heal_all();
                        if let Some(profile) = self.bandwidth {
                            self.queue_at_heal = Some(self.mesh.bandwidth_states()[&(self.addresses[profile.from], self.addresses[profile.to])]);
                        }
                    }
                    _ => return Err(format!("fleet event {}: unsupported {event:?}", self.next_event)),
                }
                self.decisions.push(json!({"event_index":self.next_event, "step":step, "now_us":now, "first_operation":records.len()}));
                self.next_event += 1;
            }
            for (from, Payload { id, .. }) in self.sockets[peer].recv_payloads() {
                if from != self.addresses[sent[id].0] || sent[id].1 != peer {
                    return Err("fleet delivery endpoint mismatch".into());
                }
                self.due.push_back(id);
            }
            self.visited = true;
        }
        if let Some(packet) = self.due.pop_front() {
            return Ok(Some(json!({"kind":"deliver", "packet":packet, "now_us":now})));
        }
        self.visit += 1;
        self.visited = false;
        let local = &mut self.local_inputs[peer];
        let bytes = if self.wide.is_some() {
            // A stalled mesh must submit the same game inputs as an unlimited one.
            wide_pressure::sample_bytes(local.frame, peer)
        } else {
            // Keep the upstream fleet's first visit-derived sample through rejected attempts.
            let input = local.staged.get_or_insert(step * 31 + peer as u32 * 7 + 1);
            input.to_le_bytes().iter().map(|byte| format!("{byte:02x}")).collect::<String>()
        };
        Ok(Some(json!({"kind":"step", "peer":peer, "now_us":now, "bytes":bytes})))
    }
}

fn index(value: &Value) -> Result<usize, String> {
    value.as_u64().and_then(|number| usize::try_from(number).ok()).ok_or_else(|| "fleet packet index".into())
}

fn run() -> Result<Value, String> {
    let mut input = String::new();
    io::stdin().take(65537).read_to_string(&mut input).map_err(|error| error.to_string())?;
    if input.len() > 65536 {
        return Err("fleet schedule bounds".into());
    }
    let raw: Value = serde_json::from_str(&input).map_err(|error| error.to_string())?;
    if raw.get("wide_pressure").is_some() {
        let request: WideRequest = serde_json::from_str(&input).map_err(|error| error.to_string())?;
        let plan = request.plan()?;
        let scenario = request.scenario();
        return execute_fleet(plan, None, scenario, Some(request));
    }
    let (raw, bandwidth) = if raw.get("bandwidth").is_some() {
        let input: ShapedSchedule = serde_json::from_value(raw).map_err(|error| error.to_string())?;
        let profile = input.bandwidth;
        if profile.from >= PLAYERS || profile.to >= PLAYERS || profile.from == profile.to
            || profile.policy.rate_bytes_per_second == 0
            || !(1..=MAX_BANDWIDTH_BYTES).contains(&profile.policy.burst_bytes)
            || !(1..=MAX_BANDWIDTH_BYTES).contains(&profile.policy.queue_capacity_bytes)
        {
            return Err("fleet bandwidth profile bounds".into());
        }
        (input.schedule, Some(profile))
    } else {
        (raw, None)
    };
    let schedule = source_schedule(raw)?;
    let scenario = json!({"format":1, "players":PLAYERS, "input_delay":schedule.config.input_delay,
        "max_prediction":schedule.config.max_prediction, "operations":[],
        "lifecycle":{"quality_us":100000000,"keepalive_us":100000000,"notify_us":500000,"timeout_us":2000000,
                     "checksum_interval":schedule.config.desync_interval,"divergent_peer":-1}});
    let plan = VisitPlan {
        players: PLAYERS, steps: schedule.config.steps, step_us: schedule.config.step_dt_ms * 1_000,
        link_seed: schedule.link_seed, links: &schedule.initial_links, events: &schedule.events,
    };
    execute_fleet(plan, bandwidth, scenario, None)
}

fn execute_fleet(plan: VisitPlan<'_>, bandwidth: Option<BandwidthProfile>, scenario: Value, wide: Option<WideRequest>) -> Result<Value, String> {
    let mut fleet = Fleet::new(plan, bandwidth, wide);
    let trace = p2p::plan(scenario, &mut |records, packets, sent| fleet.next(records, packets, sent))?;
    let stats = fleet.mesh.stats();
    let mut result = json!({"trace":trace, "events":fleet.decisions, "network":{
        "sent":stats.sent, "delivered":stats.delivered, "dropped_blocked":stats.dropped_blocked,
        "dropped_by_policy":stats.dropped_by_policy, "duplicated":stats.duplicated,
        "reordered":stats.reordered_deliveries
    }});
    if let Some(profile) = bandwidth {
        let link = (fleet.addresses[profile.from], fleet.addresses[profile.to]);
        result["bandwidth"] = json!({"profile": profile, "link": fleet.mesh.link_stats()[&link],
            "queue_at_heal": fleet.queue_at_heal, "queue_at_end": fleet.mesh.bandwidth_states()[&link]});
    }
    if let Some(wide) = fleet.wide {
        result["wide_pressure"] = wide.receipt(&fleet.mesh, &fleet.addresses);
    }
    Ok(result)
}

fn main() {
    match run() {
        Ok(result) => println!("{result}"),
        Err(error) => {
            eprintln!("fleet oracle: {error}");
            std::process::exit(2);
        }
    }
}
