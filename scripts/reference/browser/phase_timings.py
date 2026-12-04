"""Summarize wall clocks without conflating parallel labels with their rooms."""

from contextlib import ExitStack, contextmanager
import time


ROOM_PHASES = ('page_startup_us', 'session_setup_us', 'gameplay_us', 'teardown_us')


def elapsed_us(start):
    return (time.monotonic_ns() - start) // 1000


class SpectatorCellClock:
    """Account for the full cell by rounding shared interval boundaries."""

    PHASES = ('cell_setup_us', 'input_verification_us', 'source_staging_us', 'browser_tool_preparation_us',
              'export_preparation_us', 'server_startup_us', 'browser_execution_us', 'cleanup_us', 'receipt_preparation_us')

    def __init__(self):
        self._started = time.monotonic_ns()
        self._boundary_us = 0
        self._phase = 'cell_setup_us'
        self._durations = dict.fromkeys(self.PHASES, 0)

    def enter(self, phase):
        boundary_us = elapsed_us(self._started)
        self._durations[self._phase] += boundary_us - self._boundary_us
        self._boundary_us = boundary_us
        self._phase = phase

    def finish(self):
        wall = elapsed_us(self._started)
        phases = self._durations.copy()
        phases[self._phase] += wall - self._boundary_us
        return {'witness_wall_us': wall, 'cell_phase_us': phases, 'export_preparation_us': phases['export_preparation_us']}

    @contextmanager
    def cleanup_scope(self):
        with ExitStack() as owned:
            try:
                yield owned
            finally:
                self.enter('cleanup_us')


def duration(value):
    if type(value) is not int or value < 0:
        raise ValueError('browser phase duration must be a nonnegative integer')
    return value


def room_wall(timings):
    if not isinstance(timings, dict) or set(timings) != set(ROOM_PHASES):
        raise ValueError('browser room phase inventory differs')
    return sum(duration(timings[phase]) for phase in ROOM_PHASES)


def browser_walls(timings, room_count):
    if not isinstance(timings, dict) or set(timings) != {'browser_launch_us', 'browser_close_us', 'rooms'}:
        raise ValueError('browser launch and close phase inventory differs')
    rooms = timings['rooms']
    if not isinstance(rooms, list) or len(rooms) != room_count:
        raise ValueError('browser phase room count differs')
    room_us = sum(map(room_wall, rooms))
    return duration(timings['browser_launch_us']) + duration(timings['browser_close_us']) + room_us, room_us


def summarize(wall, labels):
    """Add child and measured room wall times, in microseconds."""
    elapsed = duration(wall)
    child_sum = 0
    room_walls = []
    for child, rooms in labels:
        if duration(child) > elapsed or (rooms is not None and duration(rooms) > child):
            raise ValueError('browser room, label and wave walls are inconsistent')
        child_sum += child
        if rooms is not None:
            room_walls.append(rooms)
    return {'wall_us': elapsed, 'summed_label_us': child_sum, 'summed_room_us': sum(room_walls) if room_walls else None}
