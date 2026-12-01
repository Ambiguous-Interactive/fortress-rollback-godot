"""Summarize wall clocks without conflating parallel labels with their rooms."""

import time


ROOM_PHASES = ('page_startup_us', 'session_setup_us', 'gameplay_us', 'teardown_us')


def elapsed_us(start):
    return (time.monotonic_ns() - start) // 1000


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
