"""Measure a four-row gameplay flight and its first refused boundary."""
from hashlib import blake2b, sha256
import json

from contract import fields, hex_bytes, integer
from source_wire import decode_trace


PREFIX = 'FORTRESS_P2P_FLIGHT_BOUND '
STATE_FIELDS = 'confirmed_before confirmed_after_refusal confirmed_after_accept speculative_state repaired_state'


def qualify(binary, engine, root, output, execute):
    # Adjacent high-entropy rows and constant rows exercise opposite ends of
    # the source delta codec. The fifth row is one past the four-row budget.
    entropy = [[blake2b(f'flight:{frame}:{slot}'.encode()).hexdigest() for slot in range(3)] for frame in range(5)]
    constant = [['00' * 63 + f'{slot + 1:02x}' for slot in range(3)] for _ in range(5)]
    payload = json.dumps([entropy, constant], separators=(',', ':'))
    (output / 'wide-flight-samples.json').write_text(payload + '\n')
    results = []
    for repeat in (1, 2):
        source, stderr = execute([str(binary), '--flight-bound-audit'], output / f'wide-flight-source-{repeat}.log', payload)
        if stderr.strip():
            raise ValueError('wide flight source stderr')
        godot, stderr = execute([str(engine), '--headless', '--path', str(root), '--script',
                                 'res://tests/oracle/p2p_flight_bound.gd', '--', payload], output / f'wide-flight-godot-{repeat}.log')
        rows = [line[len(PREFIX):] for line in godot.splitlines() if line.startswith(PREFIX)]
        if stderr.strip() or len(rows) != 1:
            raise ValueError('wide flight Godot completion')
        results.append((decode_trace(source), decode_trace(rows[0])))
    if results[0] != results[1]:
        raise ValueError('wide flight repeat mismatch')
    source, godot = results[0]
    if any(type(evidence) is not list or len(evidence) != 2 for evidence in (source, godot)):
        raise ValueError('wide flight distribution inventory')
    for rust, game in zip(source, godot):
        fields(rust, STATE_FIELDS + ' accepted refused', 'wide source flight')
        fields(game, STATE_FIELDS + ' rows accepted_packet_bound refused_packet_bound encoded_packet_bytes refused_code repaired_confirmed_frame',
               'wide Godot flight')
        for side in (rust, game):
            for name, expected in (('confirmed_before', -1), ('confirmed_after_refusal', -1), ('confirmed_after_accept', 3)):
                integer(side[name], expected, expected, name)
            for name in ('speculative_state', 'repaired_state'):
                hex_bytes(side[name], 28, name)
        for count, name in ((4, 'accepted'), (5, 'refused')):
            flight = rust[name]
            fields(flight, 'rows decoded_bytes compressed_bytes encoded_packet_bytes', 'wide source flight size')
            integer(flight['rows'], count, count, 'wide source flight rows')
            integer(flight['decoded_bytes'], count * 192, count * 192, 'wide source decoded size')
            integer(flight['compressed_bytes'], 1, 4096, 'wide source compressed size')
            integer(flight['encoded_packet_bytes'], 65, 4160, 'wide source encoded size')
            # Pinned v6 serializes 36 envelope bytes and four seven-byte statuses.
            if flight['encoded_packet_bytes'] - flight['compressed_bytes'] != 64:
                raise ValueError('wide flight source size')
        for name, expected in (('rows', 4), ('accepted_packet_bound', 859), ('refused_packet_bound', 858), ('encoded_packet_bytes', 859)):
            integer(game[name], expected, expected, name)
        integer(game['repaired_confirmed_frame'], 2, 2, 'wide Godot repaired frontier')
        if game['refused_code'] != 'INVALID_PACKET':
            raise ValueError('wide flight Godot refusal code')
    if any(source[0][name]['compressed_bytes'] <= source[1][name]['compressed_bytes'] for name in ('accepted', 'refused')):
        raise ValueError('wide flight compression distributions are indistinguishable')
    return {'sample_sha256': sha256((payload + '\n').encode()).hexdigest(), 'source': dict(zip(('entropy', 'constant'), source)),
            'godot': dict(zip(('entropy', 'constant'), godot))}
