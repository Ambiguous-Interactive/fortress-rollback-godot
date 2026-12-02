"""Contiguous original-input receipt frontiers for P2P witnesses."""


class InputReceipts:
    def __init__(self, endpoints, delays):
        self._delays = delays
        self.frames = [[-1] * len(delays) for _ in range(endpoints)]
        self._pending = [[set() for _ in delays] for _ in range(endpoints)]

    def submit(self, endpoint, slot, frame):
        # The first submission installs this local slot's agreed delay padding.
        self.frames[endpoint][slot] = frame

    def deliver(self, endpoint, slots, start_frame, frame_count):
        for slot in slots:
            received = self.frames[endpoint][slot]
            pending = self._pending[endpoint][slot]
            delay = self._delays[slot]
            if received == -1 and start_frame == delay:
                received = delay - 1
            pending.update(range(max(start_frame, received + 1), start_frame + frame_count))
            while received + 1 in pending:
                received += 1
                pending.remove(received)
            self.frames[endpoint][slot] = received

    def frontier(self, endpoint):
        return min(self.frames[endpoint])
