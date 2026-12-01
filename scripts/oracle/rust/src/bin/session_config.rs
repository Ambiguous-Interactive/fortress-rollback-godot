#[path = "../source_revision.rs"]
mod source_revision;

use fortress_rollback::{
    __internal::{InputQueue, SavedStates},
    Config, DesyncDetection, FortressError, FortressRequest, InputQueueConfig, InvalidRequestKind, Message, NonBlockingSocket, PlayerHandle, PlayerType, ProtocolConfig, SaveMode,
    SessionBuilder,
};
use serde_json::json;

#[derive(Debug)]
struct Game;

impl Config for Game {
    type Input = u8;
    type State = u8;
    type Address = u8;
}

struct IdleSocket;

impl NonBlockingSocket<u8> for IdleSocket {
    fn send_to(&mut self, _: &Message, _: &u8) {}

    fn receive_all_messages(&mut self) -> Vec<(u8, Message)> {
        Vec::new()
    }
}

fn peer(builder: SessionBuilder<Game>) -> Result<fortress_rollback::P2PSession<Game>, FortressError> {
    builder
        .add_player(PlayerType::Local, PlayerHandle::new(0))?
        .add_player(PlayerType::Remote(1), PlayerHandle::new(1))?
        .start_p2p_session(IdleSocket)
}

fn local_peer(builder: SessionBuilder<Game>) -> Result<fortress_rollback::P2PSession<Game>, FortressError> {
    builder
        .add_player(PlayerType::Local, PlayerHandle::new(0))?
        .add_player(PlayerType::Local, PlayerHandle::new(1))?
        .start_p2p_session(IdleSocket)
}

fn first_saved_frames(session: &mut fortress_rollback::P2PSession<Game>) -> Result<Vec<i32>, FortressError> {
    let mut frames = Vec::new();
    for sample in [42, 43] {
        for player in 0..2 {
            session.add_local_input(PlayerHandle::new(player), sample)?;
        }
        let mut advances = 0;
        for request in session.advance_frame()? {
            match request {
                FortressRequest::SaveGameState { cell, frame } => {
                    assert!(cell.save(frame, Some(sample), Some(u128::from(sample))));
                    frames.push(frame.as_i32());
                }
                FortressRequest::AdvanceFrame { inputs } => {
                    assert_eq!(inputs.len(), 2);
                    assert!(inputs.iter().all(|(input, _)| *input == sample));
                    advances += 1;
                }
                FortressRequest::LoadGameState { .. } => panic!("loaded without a rollback"),
            }
        }
        assert_eq!(advances, 1, "advance both local inputs exactly once");
    }
    // The first Rust tick may ask for the same initial save cell twice.
    frames.dedup();
    Ok(frames)
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let revision = source_revision::compiled()?;
    let default_peer = peer(SessionBuilder::new())?;
    let default_sync = SessionBuilder::<Game>::new().start_synctest_session()?;
    let dense = first_saved_frames(&mut local_peer(SessionBuilder::new())?)? == [0, 1];
    let mut sparse = local_peer(SessionBuilder::new().with_save_mode(SaveMode::Sparse))?;
    assert_eq!(first_saved_frames(&mut sparse)?, [0], "sparse control skips the frame-1 save");
    let DesyncDetection::On { interval } = default_peer.desync_detection() else {
        panic!("default peer desync detection is disabled");
    };

    assert!(matches!(
        (InputQueueConfig { queue_length: 1 }).validate(),
        Err(FortressError::InvalidRequestStructured {
            kind: InvalidRequestKind::QueueLengthTooSmall { length: 1 },
        })
    ));
    let mut queue = InputQueue::<Game>::with_queue_length(0, 2).expect("minimum input queue");
    queue.set_frame_delay(1)?;
    let raw_delay_rejection = matches!(
        queue.set_frame_delay(2),
        Err(FortressError::InvalidRequestStructured {
            kind: InvalidRequestKind::FrameDelayTooLarge { delay: 2, max_delay: 1 },
        })
    );
    assert!(raw_delay_rejection, "raw delay must reject with FrameDelayTooLarge");

    let mut accepted_delay = Vec::new();
    for delay in [118, 119] {
        let session = peer(SessionBuilder::new().with_input_delay(delay)?)?;
        accepted_delay.push(session.input_delay(PlayerHandle::new(0))?);
    }
    let Err(FortressError::InvalidRequestStructured {
        kind:
            InvalidRequestKind::ConfigValueOutOfRange {
                field: "max_prediction + input_delay",
                min: 0,
                max: queue_bound,
                actual: 128,
            },
    }) = peer(SessionBuilder::new().with_input_delay(120)?)
    else {
        panic!("delay 120 must reject at the constructor's combined queue bound");
    };
    let default_queue = InputQueue::<Game>::new(0).expect("default input queue");
    assert_eq!(queue_bound + 1, default_queue.queue_length() as u64);
    assert!(matches!(
        SessionBuilder::<Game>::new().with_check_distance(8).start_synctest_session(),
        Err(FortressError::InvalidRequestStructured {
            kind: InvalidRequestKind::CheckDistanceTooLarge { check_dist: 8, max_prediction: 8 },
        })
    ));
    assert!(matches!(
        peer(SessionBuilder::new().with_desync_detection_mode(DesyncDetection::On { interval: 0 })),
        Err(FortressError::InvalidRequestStructured {
            kind: InvalidRequestKind::ConfigValueOutOfRange {
                field: "desync_detection.interval",
                min: 1,
                max: 4_294_967_295,
                actual: 0,
            },
        })
    ));
    let protocol = ProtocolConfig {
        max_checksum_history: 0,
        ..ProtocolConfig::default()
    };
    assert!(matches!(
        peer(SessionBuilder::new().with_protocol_config(protocol)),
        Err(FortressError::InvalidRequestStructured {
            kind: InvalidRequestKind::ConfigValueOutOfRange {
                field: "max_checksum_history",
                min: 1,
                max: u64::MAX,
                actual: 0,
            },
        })
    ));
    for size in [1, 4097] {
        peer(SessionBuilder::new().with_protocol_config(ProtocolConfig {
            max_checksum_history: size,
            ..ProtocolConfig::default()
        }))?;
    }
    let lockstep = peer(SessionBuilder::new().with_max_prediction_window(0))?;
    let checksum_off = peer(SessionBuilder::new().with_desync_detection_mode(DesyncDetection::Off))?;
    let one_frame_checksums = DesyncDetection::On { interval: 1 };
    let checksum_one = peer(SessionBuilder::new().with_desync_detection_mode(one_frame_checksums))?;
    peer(SessionBuilder::new().with_desync_detection_mode(DesyncDetection::On { interval: u32::MAX }))?;
    let bounds = json!({
        "queue_minimum": queue.queue_length(),
        "raw_delay_maximum": queue.frame_delay(),
        "raw_delay_rejection": "FrameDelayTooLarge",
        "session_delay_118": accepted_delay[0],
        "session_delay_119": accepted_delay[1],
        "session_delay_120": "max_prediction + input_delay",
        "lockstep_prediction": lockstep.max_prediction(),
        "lockstep_history": SavedStates::<u8>::new(0).states.len(),
        "prediction_128": peer(SessionBuilder::new().with_input_queue_config(InputQueueConfig { queue_length: 131 })
            .with_max_prediction_window(128))?.max_prediction(),
        "prediction_129": peer(SessionBuilder::new().with_input_queue_config(InputQueueConfig { queue_length: 131 })
            .with_max_prediction_window(129))?.max_prediction(),
        "check_distance_below_window": SessionBuilder::<Game>::new().with_check_distance(7).start_synctest_session()?.check_distance(),
        "check_distance_at_window": "CheckDistanceTooLarge",
        "checksum_interval_off": checksum_off.desync_detection() == DesyncDetection::Off,
        "checksum_interval_one": checksum_one.desync_detection() == one_frame_checksums,
        "checksum_interval_zero_as_on": "desync_detection.interval",
        "checksum_history_zero": "max_checksum_history",
        "checksum_history_one": true,
        "checksum_history_4097": true,
    });
    println!(
        "{}",
        json!({
            "source_revision": revision,
            "defaults": {
                "players": default_peer.num_players(),
                "prediction": default_peer.max_prediction(),
                "check_distance": default_sync.check_distance(),
                "input_delay": default_peer.input_delay(PlayerHandle::new(0))?,
                "queue": queue_bound + 1,
                "snapshot_slots": SavedStates::<u8>::new(default_peer.max_prediction()).states.len(),
                "dense_snapshots": dense,
                "checksum_interval": interval,
                "checksum_history": ProtocolConfig::default().max_checksum_history,
            },
            "bounds": bounds,
        })
    );
    Ok(())
}
