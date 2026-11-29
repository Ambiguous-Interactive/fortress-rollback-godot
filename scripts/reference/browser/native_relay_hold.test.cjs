const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { test } = require('node:test');
const { runInNewContext } = require('node:vm');
const { instrumentNativeWire } = require('./native_online.cjs');
const { createRelayWireTrace, decodeRelayDelivery } = require('./native_relay_trace.cjs');
const { createRelayHold, RELAY_HOLD_PREFIX } = require('./native_relay_hold.cjs');
const { readRelayWireDiagnostic, readRelayWireReceipt } = require('./native_relay_control.cjs');
const { relayExpiryTraffic } = require('./native_relay_proxy.cjs');
const { boundedRoom } = require('./webrtc_watchdog.cjs');

const [room, first, second, other] = ['11', '22', '33', '44'].map(value => value.repeat(16));
const token = '12'.repeat(16);
const bytes = value => Buffer.from(value, 'hex');
const sha256 = packet => createHash('sha256').update(packet).digest('hex');
const name = text => Buffer.concat([Buffer.from([0xa0 + text.length]), Buffer.from(text)]);

function envelope(sender, recipient, kind, value = token) {
  const payload = Buffer.concat([bytes(room), bytes('f552020001000000'), Buffer.from([kind, 0, 0, 0]),
    Buffer.alloc(kind === 4 ? 2 : kind === 2 ? 8 : 0), bytes(value)]);
  return Buffer.concat([bytes('4653523101' + room + sender + recipient), Buffer.from([payload.length, 0, 0, 0]), payload]);
}

function delivered(packet, sender, epoch, seq) {
  return Buffer.concat([bytes('85'), name('from_player'), bytes('c410' + sender), name('encoding'), name('message_pack'),
    name('payload'), Buffer.from([0xc4, packet.length]), packet, name('seq'), Buffer.from([seq]), name('epoch'), Buffer.from([epoch])]);
}

function serverEvent(packet, epoch, seq, ordinal, socket_ordinal) {
  const sender = packet.subarray(21, 37).toString('hex');
  const recipient = packet.subarray(37, 53).toString('hex');
  return { sender, recipient, kind: packet[81], epoch, seq: String(seq), ordinal, socket_ordinal, at_ns: 4000 + ordinal,
    envelope_bytes: packet.length, envelope_sha256: sha256(packet), payload_sha256: sha256(packet.subarray(57)) };
}

test('hold console batches survive unavailable final reads and join both stamped directions', async t => {
  const previous = { debug: console.debug, performance: globalThis.performance, setInterval, clearInterval };
  t.after(() => {
    console.debug = previous.debug;
    globalThis.performance = previous.performance;
    globalThis.setInterval = previous.setInterval;
    globalThis.clearInterval = previous.clearInterval;
  });
  let now = 10, controllerNow = 800, index = 1;
  const timers = new Map();
  globalThis.performance = { now: () => now };
  globalThis.setInterval = callback => { timers.set(callback, callback); return callback; };
  globalThis.clearInterval = callback => timers.delete(callback);

  const local = createRelayWireTrace(RELAY_HOLD_PREFIX);
  const remote = createRelayWireTrace(RELAY_HOLD_PREFIX);
  const offPair = createRelayWireTrace(RELAY_HOLD_PREFIX);
  const uuids = [other, first, second];
  const receipt = createRelayHold(room, uuids);
  const messages = [];
  console.debug = text => {
    messages.push({ index, text });
    receipt.record(index, text, controllerNow++);
  };
  local.bind(room, first, uuids);
  remote.bind(room, second, uuids);
  offPair.bind(room, other, uuids);
  const report = envelope(first, second, 4);
  const reply = envelope(second, first, 5);

  local.record('send', report, 1);
  remote.recordEngine('native', first, report.subarray(57).toString('hex'), 6, '18', 0);
  local.beginHold(() => 1, now);
  index = 2;
  remote.beginHold(() => 1, now);
  index = 0;
  offPair.beginHold(() => 1, now);
  assert.equal(timers.size, 2);
  now = 11;
  local.record('send', report, 2);
  remote.record('raw', delivered(report, first, 7, 20));
  remote.recordEngine('native', first, report.subarray(57).toString('hex'), 7, '20', 0);
  remote.record('send', reply, 3);
  local.record('raw', delivered(reply, second, 8, 30)).hold_gate_match = true;
  local.record('raw', delivered(envelope(other, first, 5), other, 8, 30));
  local.record('raw', delivered(envelope(second, first, 5, '00'.repeat(16)), second, 8, 31));
  index = 1;
  now = 1010;
  [...timers.values()][0]();
  index = 2;
  [...timers.values()][1]();
  const afterFirstBatch = receipt.snapshot();
  assert.equal(afterFirstBatch.pages[0].streams.send.events.length, 1);
  assert.equal(afterFirstBatch.pages[1].streams.raw.events.length, 1);

  let finalReadStarted = false;
  const page = { evaluate() {
    finalReadStarted = true;
    return new Promise(() => {});
  } };
  const finalRead = assert.rejects(boundedRoom(() => readRelayWireReceipt(page), 5, 'final page receipt'), /final page receipt deadline/);
  await Promise.resolve();
  assert.equal(finalReadStarted, true);

  now = 1020;
  local.record('send', report, 4);
  remote.record('raw', delivered(report, first, 7, 21));
  remote.recordEngine('native', first, report.subarray(57).toString('hex'), 7, '21', 0);
  remote.record('send', reply, 5);
  local.record('raw', delivered(reply, second, 8, 32));
  index = 1;
  local.endHold('release', now);
  index = 2;
  remote.endHold('terminal', now);
  assert.equal(timers.size, 0);
  const [send] = afterFirstBatch.pages[0].streams.send.events;
  assert.equal(send.socket_ordinal, 2);
  assert.equal(afterFirstBatch.pages[0].streams.send.events.length, 1, 'later batching must not mutate an earlier snapshot');

  const ingress = [
    serverEvent(report, 7, 20, 1, 2), serverEvent(report, 7, 21, 4, 4), serverEvent(reply, 8, 30, 2, 3), serverEvent(reply, 8, 32, 5, 5),
    serverEvent(envelope(first, other, 4), 6, 20, 3, 2),
  ];
  const writes = ingress.filter(event => event.seq !== '21').map(event => ({ ...event, actual_recipient: event.recipient }));
  writes.push({ ...ingress[1], actual_recipient: other });
  const server = { room, roster: [first, second, other], clock: 'server.monotonic',
    streams: { ingress: { quality: { events: ingress } }, write: { quality: { events: writes } } } };
  await finalRead;

  const retained = receipt.snapshot(server);
  assert.deepEqual(retained.links, [first + '/' + second, second + '/' + first]);
  assert.deepEqual(retained.pages.map(page => page.end_reason), ['release', 'terminal']);
  assert.deepEqual(retained.pages.map(page => page.started_ms), [10, 10]);
  const joins = Object.fromEntries(retained.packets.filter(packet => packet.seq).map(packet => [packet.seq, packet]));
  assert.deepEqual(joins['20'].stages, { send: 2, ingress: [1], write: [1], raw: [1] });
  assert.deepEqual(joins['30'].stages, { send: 1, ingress: [2], write: [2], raw: [1] });
  assert.deepEqual(joins['21'].stages.write, [], 'an unaddressed write cannot fill a stage');
  assert.deepEqual(joins['31'].stages.ingress, []);
  assert.deepEqual(joins['31'].stages.write, []);
  assert.deepEqual(joins['31'].report_candidates, []);
  const preHold = { epoch: 6, seq: '18' };
  assert.deepEqual(joins['30'].report_candidates, [preHold, { epoch: 7, seq: '20' }]);
  assert.deepEqual(joins['30'].joined_report_candidates, [{ epoch: 7, seq: '20' }]);
  assert.deepEqual(joins['32'].report_candidates, [preHold, { epoch: 7, seq: '20' }, { epoch: 7, seq: '21' }]);
  assert.deepEqual(joins['32'].joined_report_candidates, [{ epoch: 7, seq: '20' }, { epoch: 7, seq: '21' }]);
  assert.equal(retained.pages[0].streams.raw.events[0].hold_gate_match, true);
  assert.ok(messages.every(({ index }) => index !== 0));
  const staleStamp = serverEvent(report, 6, 19, 6, 2);
  ingress.push(staleStamp);
  const withReusedOrdinal = receipt.snapshot(server).packets;
  assert.equal(withReusedOrdinal.find(packet => packet.seq === '20').stages.send, null);
  assert.ok(withReusedOrdinal.some(packet => packet.seq === null && packet.stages.send === 2));
  assert.equal(retained.server_clock, 'server.monotonic');
  assert.equal(retained.page_clock, 'page.performance.now');
  assert.equal(retained.controller_clock, 'controller.performance.now');
  assert.ok(retained.server.ingress.every(event => event.recipient !== other));

  const stale = messages.find(({ index, text }) => index === 1 && text.includes('"seq":"30"'));
  receipt.record(2, stale.text, controllerNow++);
  assert.match(receipt.snapshot().errors[2], /invalid relay hold checkpoint/);
  assert.equal(receipt.snapshot(server).packets.length, withReusedOrdinal.length);

  const malformed = createRelayHold(room, uuids);
  const [start, batch, end] = messages.filter(({ index }) => index === 1).map(({ text }) => text);
  malformed.record(1, start, 1);
  malformed.record(1, batch, 2);
  const duplicate = JSON.parse(end.slice(RELAY_HOLD_PREFIX.length));
  duplicate.streams.send.events[0].socket_ordinal = 2;
  malformed.record(1, RELAY_HOLD_PREFIX + JSON.stringify(duplicate), 3);
  assert.match(malformed.snapshot().errors[1], /invalid relay hold checkpoint packet/);
  assert.equal(malformed.snapshot(server).packets.length, 3, 'a duplicate socket ordinal cannot replace a retained send');
});


test('relay hold keeps the first observations at capacity without changing the reply gate', async () => {
  const result = createRelayHold(room, [first, second, other], 2);
  const trace = createRelayWireTrace;
  let now = 10, scheduler;
  const emitted = [];
  class Socket {
    static OPEN = 1;
    readyState = 1;
    bufferedAmount = 0;
    addEventListener(_kind, receive) { this.receive = receive; }
    send(packet) { emitted.push(packet); }
  }
  const realm = {
    window: {}, WebSocket: Socket, RTCPeerConnection: class {}, Uint8Array, ArrayBuffer, DataView, performance: { now: () => now },
    console: { debug: text => result.record(0, text, now * 4) },
    setInterval: callback => { scheduler = callback; return 1; },
    clearInterval: () => { scheduler = null; },
  };
  runInNewContext(`(${instrumentNativeWire})(false, '', (${trace})(${JSON.stringify(RELAY_HOLD_PREFIX)}, 2, 45000, (${decodeRelayDelivery})))`, realm);
  const { fortressNativeWire: wire, WebSocket } = realm.window;
  const socket = new WebSocket();
  wire.bind(room, first, [other, first, second]);
  const send = (kind, value) => socket.send(envelope(first, second, kind, value));
  const reply = (sender, seq, value) => socket.receive({ data: delivered(envelope(sender, first, 5, value), sender, 8, seq) });

  send(4);
  wire.arm();
  reply(second, 1);
  reply(other, 2);
  assert.equal(wire.status().control_round_trips.relay, 0, 'a pre-hold report and an unrelated endpoint cannot satisfy readiness');
  send(4);
  send(2);
  assert.equal(wire.recordHoldReadiness('relay'), null);
  now = 11;
  reply(second, 3);
  assert.ok(wire.recordHoldReadiness('relay'));
  reply(second, 4);
  assert.equal(wire.status().control_round_trips.relay, 1, 'a duplicate reply cannot satisfy readiness again');
  now = 1010;
  scheduler();
  for (let index = 5; index <= 7; index++) send(4, index.toString(16).padStart(2, '0').repeat(16));
  await wire.release();
  assert.equal(scheduler, null);
  const { send: sent, raw } = result.snapshot().pages[0].streams;
  assert.deepEqual(raw.events.map(event => [event.seq, event.hold_gate_match]), [['1', undefined], ['3', true]]);
  assert.equal(raw.count, 3);
  assert.equal(raw.omitted, 1);
  assert.deepEqual(sent.events.map(event => event.socket_ordinal), [2, 3]);
  assert.equal(sent.count, 4);
  assert.equal(sent.omitted, 2);
  assert.equal(Buffer.from(emitted.at(-1)).readUInt32LE(81), 2, 'held input sends only during release');
});

test('relay wire receipt exports the exact retained bytes at the page cutoff', async () => {
  // Value: protects=full and scoped receipt digests and cutoff; fails_when=export needs page crypto or uses a stamp as packet identity; seam=page receipt
  const realm = {
    window: {}, WebSocket: class {}, RTCPeerConnection: class {}, ArrayBuffer, DataView, Uint8Array, performance: { now: () => 50 }, btoa,
    crypto: globalThis.crypto,
  };
  runInNewContext(`(${instrumentNativeWire})(false, '', (${createRelayWireTrace})('', 512, 45000, (${decodeRelayDelivery}), true))`, realm);
  const { fortressNativeWire: wire, fortressNativeRelayTrace: trace } = realm.window;
  trace.bind(room, second, [first, second, other]);

  const report = envelope(first, second, 4);
  const conflict = envelope(first, second, 4, 'f0'.repeat(16));
  function record(packet) {
    const carrier = Buffer.concat([bytes('01'), delivered(packet, first, 7, 20)]);
    trace.record('raw', carrier, null, trace.recordCarrier(carrier));
    trace.recordEngine('sdk', first, packet.toString('hex'), 7, '20', -1, true);
    trace.recordEngine('native', first, packet.subarray(57).toString('hex'), 7, '20', 0, true);
    return carrier;
  }
  const extraCarrier = Buffer.alloc(2049);
  extraCarrier[0] = 1;
  assert.equal(trace.recordCarrier(extraCarrier.subarray(0, 2048)), 1);
  assert.equal(trace.recordCarrier(extraCarrier), undefined);
  for (let index = 0; index < 130; index++) record(report);
  const changedCarrier = record(conflict);

  const links = [first + '/' + second];
  const full = JSON.parse(JSON.stringify({ ...await trace.freeze(), sockets: 0 }));
  const scoped = JSON.parse(JSON.stringify({ ...await trace.freeze(links), sockets: 0 }));
  realm.crypto = { subtle: { digest() { throw new Error('page digest unavailable during relay receipt'); } } };
  assert.deepEqual(wire.relayWireTrace(), wire.relayWireTrace([]));
  const page = { async evaluate(operation, selected) {
    return runInNewContext(`(${operation})(${JSON.stringify(selected)})`, realm);
  } };
  assert.deepEqual(await readRelayWireReceipt(page), full);
  assert.deepEqual(await readRelayWireReceipt(page, links), scoped);
  assert.equal(full.streams.raw.quality.omitted, 3);
  assert.equal(scoped.streams.raw.quality.omitted, 0);
  const { events } = full.streams.raw.quality;
  assert.equal(events.at(-2).envelope_sha256, sha256(report));
  assert.equal(events.at(-1).envelope_sha256, sha256(conflict));
  assert.equal(events.at(-1).payload_sha256, sha256(conflict.subarray(57)));
  assert.equal(full.carriers.skipped, 1);
  assert.equal(full.carriers.events[0].carrier_sha256, sha256(extraCarrier.subarray(0, 2048)));
  assert.equal(full.carriers.events.at(-1).carrier_sha256, sha256(changedCarrier));
  const pending = readRelayWireReceipt(page);
  record(report);
  assert.deepEqual(await pending, full);
  assert.equal((await readRelayWireReceipt(page)).streams.raw.quality.count, 132);
});

test('focused expiry coverage keeps per-link eviction and the page cutoff', async () => {
  // Value: protects=stage absence attribution; fails_when=focused capture hides eviction or appears complete before expiry; seam=receipt export
  let now = 1;
  const trace = runInNewContext(`(${createRelayWireTrace})('', 512, 45000, (${decodeRelayDelivery}))`, {
    ArrayBuffer, DataView, Uint8Array, performance: { now: () => now }, btoa,
  });
  trace.bind(room, second, [first, second, other]);
  const selected = first + '/' + second;
  const candidate = envelope(first, second, 4);
  const unrelated = envelope(other, second, 4);
  function native(sender, packet) {
    trace.recordEngine('native', sender, packet.subarray(57).toString('hex'), 7, String(now), 0, true);
  }
  const page = { async evaluate(_operation, links) { return JSON.stringify(trace.encodeReceipt(links)); } };
  const expiry = { page_ms: 1025, frontier: { room, sender: first, recipient: second, packets: [{ kind: 4 }] } };
  const coverage = async () => {
    const receipt = await readRelayWireReceipt(page, [selected]);
    const [row] = relayExpiryTraffic([expiry], { rows: [] }, [receipt]);
    return { receipt, row };
  };
  for (now = 1; now <= 513; ++now) native(other, unrelated);
  now = 514;
  native(first, candidate);
  let { receipt, row } = await coverage();
  assert.equal(row.page_coverage, 'partial');
  assert.equal(row.page_stage_coverage.capture_at_ms, 514);
  assert.equal(receipt.streams.native.quality.omitted, 513);
  assert.equal(row.page_stage_coverage.evicted_through_ms.native, null);

  now = 1025;
  assert.equal((await coverage()).row.page_coverage, 'partial');
  now = 1026;
  ({ receipt, row } = await coverage());
  assert.equal(row.page_coverage, 'retained');
  assert.deepEqual(row.page_stage_coverage.evicted_through_ms, { raw: null, sdk: null, native: null });

  for (now = 1027; now < 1539; ++now) native(first, candidate);
  ({ receipt, row } = await coverage());
  assert.equal(row.page_coverage, 'partial');
  assert.deepEqual(row.page_stage_coverage.evicted_through_ms, { raw: null, sdk: null, native: 514 });
  const { events } = receipt.streams.native.quality;
  assert.equal(events.length, 512);
  assert.equal(events[0].at_ms, 1027);
  assert.ok(events.every(event => event.sender === first && event.envelope_sha256 === sha256(candidate)));
  const [old] = relayExpiryTraffic([expiry], { rows: [] }, [{ ...receipt, capture_at_ms: undefined }]);
  assert.equal(old.page_coverage, 'partial');
  const malformed = structuredClone(receipt);
  delete malformed.streams.sdk.quality.evicted_through_ms;
  malformed.streams.native.quality.evicted_through_ms[first] = null;
  const [unknown] = relayExpiryTraffic([expiry], { rows: [] }, [malformed]);
  assert.equal(unknown.page_coverage, 'partial');
});

test('relay wire diagnostics enforce the clock cutoff after reading a page', async t => {
  // Value: protects=absolute relay receipt deadline; fails_when=an overdue reply settles before its timer callback; seam=controller receipt
  const previous = globalThis.performance;
  t.after(() => { globalThis.performance = previous; });
  let now = 100;
  globalThis.performance = { now: () => now };
  const text = JSON.stringify({ streams: {}, carriers: { events: [] } });
  const read = elapsed => {
    now = 100;
    const page = { evaluate() {
      return Promise.resolve().then(() => {
        now += elapsed;
        return text;
      });
    } };
    return readRelayWireDiagnostic(page, [], 5000, 'native peer 6 relay wire receipt');
  };
  assert.equal((await read(4999)).carrier_capture_started_ms, 100);
  for (const elapsed of [5000, 5001]) {
    await assert.rejects(read(elapsed), { message: 'absolute native peer 6 relay wire receipt deadline' });
  }
});
