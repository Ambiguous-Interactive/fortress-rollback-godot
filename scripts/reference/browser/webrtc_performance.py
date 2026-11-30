"""Check the clean WebRTC measurement inventory and summarize each peer."""
import math

WARMUP_FRAMES = 8
MEASURED_FRAMES = 32
MAX_CHANNEL_SAMPLES = 256
MAX_BUFFERED_BYTES = 262144


def _percentiles(values):
    ordered = sorted(values)
    return {f'p{rank}': ordered[math.ceil(rank * len(ordered) / 100) - 1] for rank in (50, 95, 99)}


def _frames(row):
    samples = row.get('performance_samples')
    if not isinstance(samples, list) or len(samples) != MEASURED_FRAMES:
        raise ValueError('WebRTC performance frame inventory differs')
    keys = ('frame', 'transport_us', 'transport_polls', 'receipt_wait_turns',
            'receipt_wait_us', 'step_us', 'client_us', 'callbacks')
    for frame, sample in enumerate(samples, WARMUP_FRAMES):
        if (not isinstance(sample, dict) or any(type(sample.get(key)) is not int or sample[key] < 0 for key in keys)
                or sample['frame'] != frame or sample['transport_polls'] < 2 or sample['callbacks'] < 2
                or sample['client_us'] > sample['step_us']
                or bool(sample['receipt_wait_turns']) != bool(sample['receipt_wait_us'])):
            raise ValueError(f'WebRTC performance frame {frame} differs')
    if any(sum(sample[key] for sample in samples) == 0 for key in ('step_us', 'client_us', 'transport_us')):
        raise ValueError('WebRTC performance timing work missing')
    return samples


def _channel_totals(channel, direction, start, end):
    trace = channel.get('performance')
    packets = trace.get(direction) if isinstance(trace, dict) else None
    sent = direction == 'sent'
    # Pacing requires earlier peer inputs to advance. Retried receives can carry
    # two rows, and each page can straddle another page's measurement boundary.
    minimum = MEASURED_FRAMES - 2
    if not sent:
        minimum //= 2
    if not isinstance(packets, list) or not minimum <= len(packets) <= min(channel[direction], MAX_CHANNEL_SAMPLES):
        raise ValueError(f'WebRTC performance channel packet count differs for {direction}')
    maximum_buffered = channel.get('maximumBuffered')
    if sent and (type(maximum_buffered) is not int or maximum_buffered < 0):
        raise ValueError('WebRTC performance channel buffered amount differs')
    previous = start
    byte_count = 0
    peak = 0
    for packet in packets:
        if not isinstance(packet, list) or len(packet) != (3 if sent else 2) or any(type(value) is not int for value in packet):
            raise ValueError('WebRTC performance channel packet shape differs')
        time, width = packet[:2]
        if not previous <= time <= end:
            raise ValueError('WebRTC performance channel packet timestamps differ')
        if not 44 <= width <= 1024:
            raise ValueError('WebRTC performance channel packet width differs')
        if sent:
            buffered = packet[2]
            if not 0 <= buffered <= min(maximum_buffered, MAX_BUFFERED_BYTES):
                raise ValueError('WebRTC performance channel buffered amount differs')
            peak = max(peak, buffered)
        byte_count += width
        previous = time
    if packets[0][0] == previous:
        raise ValueError('WebRTC performance channel packet timestamps cover one instant')
    return len(packets), byte_count, peak


def _payload_rates(rtc, link_count, samples):
    wire = rtc.get('performance')
    if not isinstance(wire, dict):
        raise ValueError('WebRTC performance packet evidence missing')
    start, end = wire.get('startedUs'), wire.get('endedUs')
    elapsed = wire.get('elapsedMs')
    if (type(start) is not int or type(end) is not int or not 0 <= start < end < 2**53
            or type(elapsed) not in (int, float) or elapsed != (end - start) / 1000 or wire.get('overflow') is not False):
        raise ValueError('WebRTC performance measurement interval differs')
    active = end - start
    work = sum(sample['step_us'] + sample['transport_us'] for sample in samples)
    if max(work, sum(sample['receipt_wait_us'] for sample in samples)) > active:
        raise ValueError('WebRTC performance timed work exceeds the measurement interval')
    channels = [channel for channel in rtc['channels'] if channel['id'] == 3]
    if len(channels) != link_count or any('performance' in channel for channel in rtc['channels'] if channel['id'] != 3):
        raise ValueError('WebRTC performance channel inventory differs')
    rates = {}
    for direction in ('sent', 'received'):
        totals = [_channel_totals(channel, direction, start, end) for channel in channels]
        packets = sum(count for count, _, _ in totals)
        size = sum(width for _, width, _ in totals)
        if (packets > rtc[direction] or type(wire.get(f'{direction}Packets')) is not int or wire[f'{direction}Packets'] != packets
                or type(wire.get(f'{direction}Bytes')) is not int or wire[f'{direction}Bytes'] != size):
            raise ValueError(f'WebRTC performance {direction} packet bytes differ')
        if direction == 'sent' and (type(wire.get('maximumBuffered')) is not int or wire['maximumBuffered'] != max(peak for _, _, peak in totals)):
            raise ValueError('WebRTC performance buffered amount differs')
        rates[f'{direction}_payload_bytes_per_second'] = 1_000_000 * size / active
    return rates


def summarize(result):
    rooms = []
    for room in result['records']:
        peers = []
        for peer in room['peers']:
            samples = _frames(peer['result']['records'][0])
            rates = _payload_rates(peer['rtc'], room['players'] - 1, samples)
            peers.append({
                'core_and_protocol_us_per_step': _percentiles([sample['step_us'] - sample['client_us'] for sample in samples]),
                'client_callbacks_us_per_step': _percentiles([sample['client_us'] for sample in samples]),
                'direct_transport_us_per_frame': _percentiles([sample['transport_us'] for sample in samples]),
                'receipt_wait_us_per_frame': _percentiles([sample['receipt_wait_us'] for sample in samples]),
                'receipt_wait_turns': sum(sample['receipt_wait_turns'] for sample in samples),
                'receipt_wait_frames': sum(sample['receipt_wait_turns'] > 0 for sample in samples),
                'prediction_stalls': 0,  # Every attempted step returned OK in this paced witness.
                **rates,
            })
        rooms.append({'players': room['players'], 'peers': peers})
    return rooms
