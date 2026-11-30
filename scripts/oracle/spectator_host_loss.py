"""Check the pinned single-host timeout policy and Godot's immediate-stop policy."""
import json
import struct

from launch import ROOT, digest, execute
from replay_launch import compare
from source_wire import decode_trace

TIMES = (59999, 60001, 99999, 100000, 100001, 100002, 100003, 100004)
CONTROLS = {
    'early-expiry': 'godot[0][2].callbacks: count mismatch',
    'service-before-expiry': 'godot[0][3].callbacks: count mismatch',
}


def expected_turns(*, pinned=False, control=None):
    """Build expected callbacks and canonical bytes from the original confirmed rows."""
    frame = state = 0
    turns = []
    expiry = 2 if control == 'early-expiry' else 3
    for index, time in enumerate(TIMES):
        live = index < expiry
        service_first = control == 'service-before-expiry' and index == expiry
        advances = index in (0, 2, 3, 4, 5) if pinned else (live and index != 1) or service_first
        callbacks = []
        if advances:
            row = [frame * 17, frame * 18 + 31]
            callbacks.append([frame, *row])
            for value in row:
                state = (state * 17 + value + 31 + frame) % 1000000007
            frame += 1
        turn = dict(time_us=time, callbacks=callbacks, current=frame, frontier=4, state=struct.pack('<II', frame, state).hex())
        if pinned:
            events = {1: [['NetworkInterrupted', '0', 40]], 4: [['Disconnected', '0']]}
            turn.update(lifecycle='Running', hosts=int(index < 4), poll_events=events.get(index, []), advance_events=[],
                        step=None if index == 1 else ('OK' if index < 6 else 'SpectatorStreamEnded'),
                        error_frame=None if index < 6 else 5)
        else:
            turn.update(lifecycle='RUNNING' if live else 'TERMINATED',
                        reason='OK' if live else 'PROTOCOL_FAILED',
                        buffered=5 - frame, playable=4 - frame if live else 0, complete=False,
                        poll='OK' if live else ('PROTOCOL_FAILED' if index == expiry else 'TERMINATED'),
                        step=None if index == 1 else ('OK' if live or service_first else 'TERMINATED'),
                        events=[['TERMINATED', frame, 'PROTOCOL_FAILED']] if index == expiry else [])
        turns.append(turn)
    return [turns]


def expected_rust():
    return {'format': 1, 'traces': expected_turns(pinned=True)}


def validate_godot(traces):
    compare(traces, expected_turns(), 'godot')


def reject_control(label, actual):
    compare(actual, expected_turns(control=label), label)
    target = CONTROLS[label]
    try:
        validate_godot(actual)
    except ValueError as error:
        if str(error) == target:
            return
        raise ValueError(f'{label}: unexpected host-loss diagnostic: {error}') from error
    raise ValueError(f'{label}: host-loss control survived')


def check(engine, output, observe_rust):
    output.mkdir(parents=True, exist_ok=True)
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', 'res://tests/oracle/spectator_trace.gd', '--', '--host-loss']

    def capture(name, *arguments):
        stdout, stderr = execute([*command, *arguments], output / f'{name}.log', timeout=60)
        marker = 'FORTRESS_SPECTATOR_TRACE '
        lines = [line[len(marker):] for line in stdout.splitlines() if line.startswith(marker)]
        if len(lines) != 1 or any(item in stdout + stderr for item in ('SCRIPT ERROR:', 'ERROR:', 'Parse Error:')):
            raise ValueError('spectator host-loss observer failed')
        return decode_trace(lines[0])

    traces = [capture(f'godot-{repetition}') for repetition in range(2)]
    validate_godot(traces[0])
    compare(traces[0], traces[1])
    observed = output / 'observed.json'
    observed.write_text(json.dumps(traces[0], indent=2) + '\n')
    rust = observe_rust(traces[0], output, host_loss=True)
    controls = {}
    for label, diagnostic in CONTROLS.items():
        actual = capture(label, '--' + label)
        reject_control(label, actual)
        path = output / f'{label}.json'
        path.write_text(json.dumps(actual, indent=2) + '\n')
        controls[label] = {'diagnostic': diagnostic, 'observations_sha256': digest(path)}
    print('Buffered spectator host loss: matching pre-expiry callbacks, Godot stops at deadline, Rust drains through frame 4; both controls rejected')
    return {'complete': True, 'repetitions': 2, 'observations_sha256': digest(observed), 'rust': rust, 'controls': controls}
