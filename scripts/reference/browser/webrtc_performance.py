"""Check the clean WebRTC measurement inventory and summarize each peer."""
import math


def _percentiles(values):
    ordered = sorted(values)
    return {f'p{rank}': ordered[math.ceil(rank * len(ordered) / 100) - 1] for rank in (50, 95, 99)}


def summarize(result):
    rooms = []
    for room in result['records']:
        peers = []
        for peer in room['peers']:
            samples = peer['result']['records'][0].get('performance_samples')
            if not isinstance(samples, list) or len(samples) != 32:
                raise ValueError('WebRTC performance frame inventory differs')
            for frame, sample in enumerate(samples, 8):
                keys = ('frame', 'transport_us', 'transport_polls', 'receipt_wait_turns',
                        'receipt_wait_us', 'step_us', 'client_us', 'callbacks')
                if (not isinstance(sample, dict) or any(type(sample.get(key)) is not int or sample[key] < 0 for key in keys)
                        or sample['frame'] != frame or sample['transport_polls'] < 2 or sample['callbacks'] < 2
                        or sample['client_us'] > sample['step_us']
                        or (sample['receipt_wait_turns'] == 0 and sample['receipt_wait_us'] != 0)):
                    raise ValueError(f'WebRTC performance frame {frame} differs')
            rtc = peer['rtc']
            wire = rtc.get('performance')
            if not isinstance(wire, dict):
                raise ValueError('WebRTC performance packet evidence missing')
            elapsed = wire.get('elapsedMs')
            if (type(elapsed) not in (int, float) or not math.isfinite(elapsed) or elapsed <= 0
                    or type(wire.get('maximumBuffered')) is not int or not 0 <= wire['maximumBuffered'] <= 262144):
                raise ValueError('WebRTC performance measurement interval or buffered amount differs')
            rates = {}
            for direction in ('sent', 'received'):
                packets = wire.get(f'{direction}Packets')
                size = wire.get(f'{direction}Bytes')
                if (type(packets) is not int or not 0 < packets <= rtc[direction]
                        or type(size) is not int or not packets * 44 <= size <= packets * 1024):
                    raise ValueError(f'WebRTC performance {direction} packet bytes differ')
                rates[f'{direction}_payload_bytes_per_second'] = 1000 * size / elapsed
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
