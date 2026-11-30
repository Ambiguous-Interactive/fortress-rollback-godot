use super::{builder, builder_with_clock, transfer, Profile, Queue, Socket};
use fortress_rollback::{FortressError, FortressEvent, FortressRequest, InputStatus, PlayerType, SpectatorConfig, SpectatorSession};
use serde_json::{json, Value};
use std::{
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

// Value: protects=buffered timeout callbacks and stream-end frame; fails_when=source drops rows or reports early loss; why_new=other source traces keep the host live; seam=none
pub(super) fn run() -> Result<Value, String> {
    let queues = [Arc::new(Mutex::new(Queue::default())), Arc::new(Mutex::new(Queue::default()))];
    let mut host = builder(1701, 2)
        .add_player(PlayerType::Local, 0.into())
        .unwrap()
        .add_player(PlayerType::Local, 1.into())
        .unwrap()
        .add_player(PlayerType::Spectator("1".into()), 2.into())
        .unwrap()
        .start_p2p_session(Socket(queues[0].clone()))
        .unwrap();
    let elapsed = Arc::new(AtomicU64::new(0));
    let viewer_clock = elapsed.clone();
    let origin = web_time::Instant::now();
    let mut viewer = builder_with_clock(1702, 2, Arc::new(move || origin + Duration::from_micros(viewer_clock.load(Ordering::Relaxed))))
        .with_disconnect_notify_delay(Duration::from_micros(60_000))
        .with_disconnect_timeout(Duration::from_micros(100_000))
        .with_spectator_config(SpectatorConfig {
            buffer_size: 5,
            stream_delay: 1,
            max_frames_behind: 1,
            catchup_speed: 1,
            ..Default::default()
        })
        .try_start_spectator_session("0".into(), Socket(queues[1].clone()))
        .unwrap();
    for _ in 0..8 {
        host.poll_remote_clients();
        viewer.poll_remote_clients();
        transfer(&queues);
    }
    if format!("{:?}", viewer.current_state()) != "Running" {
        return Err("host-loss spectator did not synchronize".into());
    }
    for frame in 0..5 {
        for _ in 0..2 {
            for player in 0..2 {
                host.add_local_input(player.into(), (frame * 17 + player * 31 + frame * player) as u8)
                    .map_err(|error| format!("{error:?}"))?;
            }
            let requests = host.advance_frame().map_err(|error| format!("{error:?}"))?;
            match requests.as_slice() {
                [FortressRequest::AdvanceFrame { .. }] => break,
                [] => (),
                _ => return Err(format!("unexpected host requests at frame {frame}")),
            }
        }
        if host.current_frame().as_i32() != frame as i32 + 1 {
            return Err(format!("host did not confirm frame {frame} within bounded retries"));
        }
        host.poll_remote_clients();
        transfer(&queues);
        viewer.poll_remote_clients();
        transfer(&queues);
    }
    viewer.events().for_each(drop);
    let mut game_frame = 0_i32;
    let mut state = 0_i64;
    let mut turns = Vec::new();
    for time in [59_999, 60_001, 99_999, 100_000, 100_001, 100_002, 100_003, 100_004] {
        elapsed.store(time, Ordering::Relaxed);
        viewer.poll_remote_clients();
        let poll_events = observe_events(&mut viewer);
        let mut callbacks = Vec::new();
        let mut error_frame = None;
        let step = if time == 60_001 {
            None
        } else {
            Some(match viewer.advance_frame() {
                Ok(requests) => {
                    for request in requests {
                        let FortressRequest::AdvanceFrame { inputs } = request else {
                            return Err("unexpected spectator snapshot request".into());
                        };
                        let mut row = vec![game_frame];
                        for (input, status) in inputs {
                            if status != InputStatus::Confirmed {
                                return Err("spectator callback used a non-confirmed input".into());
                            }
                            state = (state * 17 + i64::from(input) + 31 + i64::from(game_frame)) % 1_000_000_007;
                            row.push(i32::from(input));
                        }
                        callbacks.push(row);
                        game_frame += 1;
                    }
                    "OK"
                }
                Err(FortressError::SpectatorStreamEnded { frame }) => {
                    error_frame = Some(frame.as_i32());
                    "SpectatorStreamEnded"
                }
                Err(error) => return Err(format!("unexpected spectator advance error: {error:?}")),
            })
        };
        let advance_events = observe_events(&mut viewer);
        let current = viewer.current_frame().as_i32();
        let frontier = current + viewer.frames_behind_host() as i32;
        let canonical = game_frame
            .to_le_bytes()
            .into_iter()
            .chain((state as u32).to_le_bytes())
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        turns.push(json!({
            "time_us": time, "current": current + 1, "frontier": frontier,
            "state": canonical, "callbacks": callbacks, "step": step, "poll_events": poll_events, "advance_events": advance_events,
            "lifecycle": format!("{:?}", viewer.current_state()), "hosts": viewer.num_hosts(), "error_frame": error_frame,
        }));
    }
    Ok(json!(turns))
}

fn observe_events(viewer: &mut SpectatorSession<Profile>) -> Vec<Value> {
    viewer
        .events()
        .map(|event| match event {
            FortressEvent::NetworkInterrupted { addr, disconnect_timeout } => json!(["NetworkInterrupted", addr, disconnect_timeout]),
            FortressEvent::Disconnected { addr } => json!(["Disconnected", addr]),
            other => json!(format!("{other:?}")),
        })
        .collect()
}
