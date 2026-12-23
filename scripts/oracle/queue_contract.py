"""Strict queue artifact schemas and exact, first-divergence comparison."""
from contract import fields, integer

from source_wire import REVIEWED_REVISION as REVISION, wire_version


def validate_bundle(value, *, source_revision=REVISION):
    wire_version(source_revision)
    fields(value, 'format upstream_revision cases', 'queue bundle')
    integer(value['format'], 1, 1, 'queue format')
    if value['upstream_revision'] != source_revision:
        raise ValueError('stale queue revision')
    cases = value['cases']
    if not isinstance(cases, list) or not 1 <= len(cases) <= 1000:
        raise ValueError('queue bundle needs 1..1000 cases')
    names = set()
    for case in cases:
        fields(case, 'name capacity input_width player operations', 'queue case')
        name = case['name']
        if not isinstance(name, str) or not name or name in names:
            raise ValueError('missing or duplicate case name')
        names.add(name)
        integer(case['capacity'], 2, 128, 'queue capacity')
        integer(case['input_width'], 1, 32, 'queue width')
        integer(case['player'], 0, 7, 'queue player')
        operations = case['operations']
        if not isinstance(operations, list) or not 1 <= len(operations) <= 10000:
            raise ValueError('queue case needs 1..10000 operations')
        for operation in operations:
            if not isinstance(operation, dict):
                raise ValueError('invalid queue operation')
            kind = operation.get('kind')
            if kind in ('read', 'confirmed', 'retained', 'discard', 'freeze_at'):
                fields(operation, 'kind frame', 'queue operation')
                integer(operation['frame'], 0, 100000, 'queue frame')
            elif kind in ('add', 'add_reclaim'):
                fields(operation, 'kind frame bytes' + (' floor' if kind == 'add_reclaim' else ''), 'queue operation')
                if kind == 'add_reclaim':
                    integer(operation['floor'], 0, 100000, 'reclaim floor')
                integer(operation['frame'], 0, 100000, 'queue frame')
                text = operation['bytes']
                if not isinstance(text, str) or len(text) != case['input_width'] * 2 or any(c not in '0123456789abcdef' for c in text):
                    raise ValueError('invalid queue input bytes')
            elif kind in ('delay', 'delay_reclaim'):
                fields(operation, 'kind value' + (' floor' if kind == 'delay_reclaim' else ''), 'queue operation')
                if kind == 'delay_reclaim':
                    integer(operation['floor'], 0, 100000, 'reclaim floor')
                integer(operation['value'], 0, 128, 'queue delay')
            elif kind == 'reset':
                fields(operation, 'kind', 'queue operation')
            else:
                raise ValueError('unknown queue operation')
    return value


def compare(expected, actual, names, counts, *, source_revision=REVISION):
    wire_version(source_revision)
    for trace in (expected, actual):
        fields(trace, 'format upstream_revision complete cases', 'queue trace')
        integer(trace['format'], 1, 1, 'queue trace format')
        if trace['upstream_revision'] != source_revision or trace['complete'] is not True:
            raise ValueError('queue trace revision or incomplete execution')
        if not isinstance(trace['cases'], list) or len(trace['cases']) != len(names):
            raise ValueError('queue trace missing or extra cases')
        for case, name, count in zip(trace['cases'], names, counts):
            fields(case, 'name records', 'queue trace case')
            if case['name'] != name or not isinstance(case['records'], list) or len(case['records']) != count:
                raise ValueError(f'{name}: missing, extra or reordered queue records')
            for index, record in enumerate(case['records']):
                location = f'{name}: operation {index}'
                fields(record, 'index kind accepted frame bytes status first_incorrect delay', location)
                integer(record['index'], index, index, location)
                integer(record['frame'], -1, 100000, location)
                integer(record['first_incorrect'], -1, 100001, location)
                integer(record['delay'], 0, 127, location)
                if type(record['accepted']) is not bool or not isinstance(record['bytes'], str):
                    raise ValueError(f'{location}: invalid accepted or bytes type')
                kind = record['kind']
                kinds = ('add', 'add_reclaim', 'read', 'confirmed', 'retained', 'delay', 'delay_reclaim', 'discard', 'reset', 'freeze_at')
                if kind not in kinds or record['status'] not in ('none', 'confirmed', 'predicted', 'disconnected'):
                    raise ValueError(f'{location}: unknown kind or status')
                if kind in ('add', 'add_reclaim'):
                    if record['bytes'] != '' or record['status'] != 'none':
                        raise ValueError(f'{location}: invalid add record payload or status')
                    if record['accepted']:
                        if record['frame'] < 0:
                            raise ValueError(f'{location}: accepted add missing frame')
                    elif record['frame'] != -1:
                        raise ValueError(f'{location}: refused add carries a frame')
                elif kind in ('read', 'confirmed', 'retained'):
                    if record['accepted']:
                        if (record['frame'] < 0 or record['status'] not in ('confirmed', 'predicted', 'disconnected')
                                or not record['bytes'] or len(record['bytes']) % 2
                                or any(c not in '0123456789abcdef' for c in record['bytes'])):
                            raise ValueError(f'{location}: invalid accepted read record')
                    elif (record['frame'], record['bytes'], record['status']) != (-1, '', 'none'):
                        raise ValueError(f'{location}: refused read carries a payload or status')
                elif kind == 'reset':
                    if not record['accepted'] or (record['frame'], record['bytes'], record['status']) != (-1, '', 'none'):
                        raise ValueError(f'{location}: invalid reset record')
                elif (record['frame'], record['bytes'], record['status']) != (-1, '', 'none'):
                    raise ValueError(f'{location}: invalid {kind} record payload or status')
    for left, right, name in zip(expected['cases'], actual['cases'], names):
        for index, (first, second) in enumerate(zip(left['records'], right['records'])):
            if first != second:
                raise ValueError(f'{name}: operation {index}: queue divergence\nRust: {first}\nGodot: {second}')
