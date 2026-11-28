//! Exercise the pinned receive cap with real flights from a larger sender budget.
use super::*;
use fortress_rollback::Frame;

const WIDTH: usize = 64;
const SLOTS: usize = 3;
const LIMIT: usize = 4;

pub(super) fn audit(value: Value) -> Result<Value, String> {
    let flights: Vec<Vec<Vec<String>>> = serde_json::from_value(value).map_err(|error| error.to_string())?;
    if flights.len() != 2 || flights.iter().any(|rows| rows.len() != LIMIT + 1 || rows.iter().any(|row| row.len() != SLOTS)) {
        return Err("flight audit input shape".into());
    }
    let cases = flights.into_iter().map(|rows| {
        let samples = rows.into_iter().map(|row| row.iter().map(|slot| input_bytes::<WIDTH>(slot)).collect())
            .collect::<Result<Vec<Vec<_>>, _>>()?;
        let refused = run(&samples, true)?;
        if refused != run(&samples, false)? {
            return Err("source refusal changed subsequent gameplay".into());
        }
        Ok(refused)
    }).collect::<Result<Vec<_>, String>>()?;
    Ok(json!(cases))
}

fn run(samples: &[Vec<FixedInput<WIDTH>>], include_refusal: bool) -> Result<Value, String> {
    let origin = web_time::Instant::now();
    let buffers: Vec<_> = (0..2).map(|_| Arc::new(Mutex::new(Buffers::default()))).collect();
    let mut sessions = Vec::new();
    let mut games = Vec::new();
    for (endpoint, buffer) in buffers.iter().enumerate() {
        let protocol = ProtocolConfig {
            clock: Some(Arc::new(move || origin)),
            protocol_rng_seed: Some(1701 + endpoint as u64),
            pending_output_limit: LIMIT + usize::from(endpoint == 0),
            ..Default::default()
        };
        let sync = SyncConfig { num_sync_packets: 1, ..Default::default() };
        let mut builder = SessionBuilder::<OracleConfig<WIDTH>>::new().with_num_players(SLOTS + 1).unwrap()
            .with_max_prediction_window(8).with_input_delay(2 * endpoint).map_err(|error| format!("{error:?}"))?
            .with_protocol_config(protocol).with_sync_config(sync);
        for slot in 0..=SLOTS {
            let player = if usize::from(slot == SLOTS) == endpoint {
                PlayerType::Local
            } else {
                PlayerType::Remote((1 - endpoint).to_string())
            };
            builder = builder.add_player(player, slot.into()).unwrap();
        }
        sessions.push(builder.start_p2p_session(Socket(buffer.clone())).map_err(|error| format!("{error:?}"))?);
        games.push(Game { frame: 0, accumulators: vec![0; SLOTS + 1], version: 2, rng: 8173, pending: 0 });
    }
    for _ in 0..8 {
        for (sender, buffer) in buffers.iter().enumerate() {
            sessions[sender].poll_remote_clients();
            for (_, message) in std::mem::take(&mut buffer.lock().unwrap().outgoing) {
                buffers[1 - sender].lock().unwrap().incoming.push((sender.to_string(), message));
            }
        }
    }
    for session in &mut sessions {
        if format!("{:?}", session.current_state()) != "Running" {
            return Err("flight audit bootstrap".into());
        }
        session.events().for_each(drop);
    }

    let mut flights = Vec::new();
    for row in samples {
        for (slot, input) in row.iter().enumerate() {
            sessions[0].add_local_input(slot.into(), *input).map_err(|error| format!("{error:?}"))?;
        }
        if apply(&mut sessions[0], &mut games[0])?.1.is_some() {
            return Err("flight audit source step".into());
        }
        let packets = std::mem::take(&mut buffers[0].lock().unwrap().outgoing);
        let input = packets.into_iter().find(|(_, packet)| serde_json::to_value(packet).unwrap()["body"].get("Input").is_some())
            .ok_or("flight audit missing emitted input")?;
        flights.push(input.1);
    }

    let accepted = &flights[LIMIT - 1];
    let refused = &flights[LIMIT];
    let row_bytes = SLOTS * WIDTH;
    let size = |packet: &Message, count: usize| -> Result<Value, String> {
        let raw = serde_json::to_value(packet).map_err(|error| error.to_string())?;
        let body = &raw["body"]["Input"];
        let compressed: Vec<u8> = serde_json::from_value(body["bytes"].clone()).map_err(|error| error.to_string())?;
        let expected = samples[..count].iter().map(|row| row.iter().flat_map(|slot| slot.0).collect()).collect::<Vec<Vec<u8>>>();
        if body["start_frame"] != 0
            || decode_with_max_len(&vec![0; row_bytes], &compressed, row_bytes * count).map_err(|error| format!("{error:?}"))? != expected {
            return Err("flight audit exact originals".into());
        }
        Ok(json!({"rows": count, "decoded_bytes": row_bytes * count, "compressed_bytes": compressed.len(),
            "encoded_packet_bytes": packet_wire_bytes(packet)?}))
    };
    let accepted_size = size(accepted, LIMIT)?;
    let refused_size = size(refused, LIMIT + 1)?;

    let mut advance_receiver = |receiver: &mut fortress_rollback::P2PSession<OracleConfig<WIDTH>>, repair: bool| -> Result<String, String> {
        receiver.add_local_input(SLOTS.into(), FixedInput::default()).map_err(|error| format!("{error:?}"))?;
        let (requests, error) = apply(receiver, &mut games[1])?;
        let repaired = requests.first().is_some_and(|request| request["kind"] == "load" && request["frame"] == 0);
        if error.is_some() || repair != repaired {
            return Err("flight audit receiver step".into());
        }
        buffers[1].lock().unwrap().outgoing.clear();
        Ok(hex(&games[1].bytes()))
    };
    // The receiver's two-frame delay leaves room for one speculative step and
    // one repair step while its own unacknowledged sends remain within LIMIT.
    for _ in 0..LIMIT - 2 {
        advance_receiver(&mut sessions[1], false)?;
    }
    let before = sessions[1].confirmed_frame().as_i32();
    let old_frame = sessions[1].current_frame();
    let deliver = |packet: &Message, receiver: &mut fortress_rollback::P2PSession<OracleConfig<WIDTH>>| {
        buffers[1].lock().unwrap().incoming.push(("0".into(), packet.clone()));
        receiver.poll_remote_clients();
        std::mem::take(&mut buffers[1].lock().unwrap().outgoing).into_iter().any(|(_, packet)| {
            serde_json::to_value(packet).unwrap()["body"].get("InputAck").is_some()
        })
    };
    if (include_refusal && deliver(refused, &mut sessions[1]))
        || sessions[1].current_frame() != old_frame || sessions[1].confirmed_frame().as_i32() != before {
        return Err("oversize source flight changed confirmation or emitted an ACK".into());
    }
    let speculative_state = advance_receiver(&mut sessions[1], false)?;
    let after_refusal = sessions[1].confirmed_frame().as_i32();
    if before != -1 || after_refusal != before || sessions[1].confirmed_inputs_for_frame(Frame::new(0)).is_ok() {
        return Err("oversize source flight staged a confirmed input".into());
    }
    if !deliver(accepted, &mut sessions[1]) {
        return Err("boundary source flight did not emit an ACK".into());
    }
    let repaired_state = advance_receiver(&mut sessions[1], true)?;
    let after_accept = sessions[1].confirmed_frame().as_i32();
    if after_accept != (LIMIT - 1) as i32 {
        return Err(format!("boundary source flight did not confirm its last row: {after_accept}"));
    }
    for (frame, row) in samples.iter().take(LIMIT).enumerate() {
        let inputs = sessions[1].confirmed_inputs_for_frame(Frame::new(frame as i32)).map_err(|error| format!("{error:?}"))?;
        if inputs[..SLOTS] != *row {
            return Err("boundary source flight changed original inputs".into());
        }
    }
    Ok(json!({"accepted": accepted_size, "refused": refused_size, "confirmed_before": before,
        "confirmed_after_refusal": after_refusal, "confirmed_after_accept": after_accept,
        "speculative_state": speculative_state, "repaired_state": repaired_state}))
}
