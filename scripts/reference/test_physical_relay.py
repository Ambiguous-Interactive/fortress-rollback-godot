"""Controls for physical relay caller and healthy-room evidence."""
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import unittest

from validate_physical_relay import caller_peak, healthy_transport, input_rows

ROOT = Path(__file__).resolve().parents[2]


def sample(at, queued, held=False):
    return {'at_ms': at, 'sockets': [{'page': 3, 'proxyKernel': {'receive': queued}, 'paused': held, 'forwarding': int(held)}]}


class PhysicalRelayTest(unittest.TestCase):
    def test_caller_peak_includes_drained_packets_immediately_published(self):
        caller = [{'stage': 'caller', 'order': 0, 'values': ['publish', 2, 'aa']},
                  {'stage': 'caller', 'order': 3, 'values': ['after', 0, '']}]
        enqueue = [{'stage': 'enqueue', 'order': i, 'values': [0, 'recipient', payload]} for i, payload in enumerate(('aa', 'bb'), 1)]
        self.assertEqual(caller_peak(caller, enqueue), 2)
        with self.assertRaisesRegex(ValueError, 'caller queue accounting differs'):
            caller_peak([{**caller[0], 'values': ['publish', 1, 'aa']}, caller[1]], enqueue)
        with self.assertRaisesRegex(ValueError, 'caller queue accounting differs'):
            caller_peak([{**caller[0], 'values': ['before', 0, '']}, caller[1]], enqueue)

    def test_healthy_carrier_must_cross_the_proxy_without_comparable_residence(self):
        socket = {'selectedIndex': 3, 'samples': [sample(100, 0), sample(110, 64), sample(130, 0)]}
        self.assertEqual(healthy_transport(socket, 105, 106, 4096)['selected_tcp_peak_bytes'], 64)
        with self.assertRaisesRegex(ValueError, 'comparable proxy residence'):
            healthy_transport(socket, 105, 185, 4096)
        with self.assertRaisesRegex(ValueError, 'lacks nearby selected TCP queue samples'):
            healthy_transport(socket, 1010, 1011, 4096)

    def test_healthy_selected_socket_must_lack_comparable_or_sustained_backlog(self):
        base = {'selectedIndex': 3, 'samples': [sample(100, 0), sample(110, 4096), sample(130, 0)]}
        with self.assertRaisesRegex(ValueError, 'reached the held peak'):
            healthy_transport(base, 105, 106, 4096)
        sustained = {**base, 'samples': [sample(100, 0), sample(110, 90, True), sample(130, 88, True), sample(150, 64, True)]}
        with self.assertRaisesRegex(ValueError, 'sustained buildup'):
            healthy_transport(sustained, 105, 106, 4096)

    def test_pin_uses_one_acknowledged_delta_reference_for_the_entire_batch(self):
        raw = bytes([24]) + struct.pack('<III', 0, 1, 0)
        wire = bytearray(80)
        wire[16:20] = b'\xf5\x52\x06\0'
        struct.pack_into('<IQ', wire, 24, 2, 4)
        struct.pack_into('<iiQ', wire, 64, 16, 14, len(raw))
        self.assertEqual(input_rows((wire + raw).hex(), {15: (1,), 16: (1,)}, 0), [(16, 1), (17, 0), (18, 1)])

    @unittest.skipUnless(shutil.which('node'), 'Node is required for browser diagnostic controls')
    def test_physical_page_diagnostics_preserve_available_pages_under_timeout(self):
        script = r"""
const assert = require('node:assert/strict');
const { collectPhysicalPages } = require(process.argv[1]);
(async () => {
  const captured = {events: [{stage: 'native'}], overflow: false};
  const results = await collectPhysicalPages([
    {evaluate: () => captured},
    {evaluate: () => new Promise(() => {})},
    {evaluate: () => {throw new Error('already closed');}},
    {evaluate: () => undefined},
  ], 30);
  assert.deepEqual(results[0], captured);
  assert.match(results[1].error, /peer 1 physical relay diagnostics/);
  assert.match(results[2].error, /already closed/);
  assert.equal(results[3], null);
})().catch(error => { console.error(error); process.exitCode = 1; });
"""
        subprocess.run(['node', '-e', script, str(ROOT / 'scripts/reference/browser/native_physical_relay.cjs')], check=True, timeout=10)


    @unittest.skipUnless(shutil.which('node'), 'Node is required for browser sampling controls')
    @unittest.skipUnless(sys.platform == 'linux', 'physical socket sampling requires Linux')
    def test_failure_stops_held_and_drain_sampling_without_mutating_snapshot(self):
        script = r"""
const assert = require('node:assert/strict');
const { PassThrough } = require('node:stream');
const { setImmediate: turn, setTimeout: pause } = require('node:timers/promises');
const { createPhysicalRelay } = require(process.argv[1]);
(async () => {
  for (const mode of ['held', 'healthy']) {
    const room = '11'.repeat(16);
    const players = ['22', '33', '44', '55'].map(byte => ({uuid: byte.repeat(16), session_id: room}));
    const event = {ordinal: 1, room, recipient: players[3].uuid};
    const wire = Buffer.alloc(123 + 16);
    wire.writeUInt32LE(2, 81);
    wire.writeBigUInt64LE(4n, 85);
    wire.writeInt32LE(18, 121);
    wire.writeBigUInt64LE(2n, 129);
    const proxy = {open: (_, inspect) => () => { inspect(event, wire); return [event]; }};
    const failures = [];
    const fixture = createPhysicalRelay(mode, () => ({page_index: 3}), proxy, error => failures.push(error));
    const upstream = new PassThrough({highWaterMark: 1});
    const browser = new PassThrough();
    fixture.bind(players);
    fixture.forward(upstream, browser, {});
    upstream.write('x');
    await turn();
    const pending = fixture.verifyDrained();
    await turn();
    const before = fixture.snapshot();
    const count = before.samples.length;
    assert.ok(count > 0);
    fixture.stopSampling();
    await assert.rejects(pending, {name: 'AbortError'});
    await pause(40);
    assert.equal(before.samples.length, count);
    assert.equal(fixture.snapshot().samples.length, count);
    assert.deepEqual(failures, []);
    upstream.destroy();
    browser.destroy();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
"""
        subprocess.run(['node', '-e', script, str(ROOT / 'scripts/reference/browser/native_physical_relay.cjs')], check=True, timeout=10)


if __name__ == '__main__':
    unittest.main()
