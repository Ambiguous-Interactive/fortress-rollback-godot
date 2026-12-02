const { setTimeout: pause } = require('node:timers/promises');
const { createFrameReader, traceProxyWrites } = require('./native_relay_proxy.cjs');
const { decodeRelayDelivery } = require('./native_relay_trace.cjs');
const { readTcpQueues } = require('./native_physical_relay.cjs');

const BASE = 8;
const RECIPIENT = 0;
const SENDER = 1;
const SAMPLES = 16;
const SAMPLE_INTERVAL_MS = 20;

function openPhysicalSocket(upstream, socket) {
  const reader = createFrameReader();
  let selection, trigger, release;
  const inlet = chunk => {
    const events = [];
    reader.push(chunk, (carrier, completion) => {
      if (!selection || trigger) return;
      const delivery = decodeRelayDelivery(carrier);
      if (!delivery) return;
      const envelope = Buffer.from(delivery.envelope);
      if (envelope.length < 133 || envelope[63] !== 3 || envelope.subarray(5, 21).toString('hex') !== selection.room
        || envelope.subarray(37, 53).toString('hex') !== selection.recipient || delivery.from !== selection.sender
        || delivery.from !== envelope.subarray(21, 37).toString('hex')
        || envelope.readInt32LE(101) + envelope.readUInt16LE(109) <= BASE) return;
      trigger = { carrier: carrier.toString('hex'), envelope: envelope.toString('hex'), ...completion, chunk: chunk.toString('hex') };
      events.push(trigger);
    });
    return events;
  };
  const forwarding = traceProxyWrites(upstream, socket, inlet, () => {
    if (!selection.held) return;
    return new Promise(resolve => {
      release = resolve;
      socket.once('close', resolve);
    });
  }, 1);
  const ports = [socket.remotePort, socket.localPort, upstream.localPort, upstream.remotePort];
  const closure = { browser: false, upstream: false };
  socket.once('close', () => { closure.browser = true; });
  upstream.once('close', () => { closure.upstream = true; });
  return {
    arm(recipient, sender, room, held) { selection = { recipient, sender, room, held }; },
    holdSender() { socket.pause(); },
    releaseSender() { socket.resume(); },
    release() { if (release) { socket.off('close', release); release(); } },
    snapshot(queues) {
      const [browser, inlet, outlet, server] = ports;
      return { ports, browser: queues(browser, inlet), proxy_browser: queues(inlet, browser), proxy_server: queues(outlet, server),
        server: queues(server, outlet), readable: upstream.readableLength, forwarding: forwarding.writableLength, paused: upstream.isPaused(),
        sender_paused: socket.isPaused(), sender_readable: socket.readableLength, closure: { ...closure }, trigger };
    },
    observed() {
      const status = reader.status();
      if (status.error || status.skipped) throw new Error('legacy relay frame reader failed: ' + JSON.stringify(status));
      return trigger && (!selection.held || (release && upstream.isPaused() && forwarding.writableNeedDrain));
    },
  };
}

async function mark(pages, key) {
  await Promise.all(pages.map(page => page.evaluate(key => { window[`fortressPhysical${key}`] = true; }, key)));
}

async function wait(pages, key, timeout) {
  await Promise.all(pages.map(async page => {
    const ready = await page.waitForFunction(key => document.body.dataset[`fortressPhysical${key}`] === 'true'
      || (document.body.dataset.fortressWebrtc !== undefined && 'failed'), key, { timeout });
    try {
      if (await ready.jsonValue() !== true) throw new Error('legacy pressure endpoint failed before ' + key);
    } finally { await ready.dispose(); }
  }));
}

async function bindPhysical(pages) {
  const uuids = await Promise.all(pages.map(page => page.evaluate(() => document.body.dataset.fortressUuid)));
  if (new Set(uuids).size !== pages.length || uuids.some(uuid => !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(uuid)))
    throw new Error('legacy pressure requires the frozen browser roster');
  const pair = pages.slice(0, 2);
  await Promise.all(pair.map((page, index) => page.evaluate(remote => { window.fortressPhysicalRemote = remote; }, uuids[1 - index])));
  return uuids;
}

async function probeSender(pages, socket, receipt) {
  const trial = { page: SENDER };
  receipt.senderTrial = trial;
  receipt.phase = 'await_sender_ready';
  await wait(pages, 'SenderReady', 2000);
  receipt.phase = 'fill_sender';
  socket.holdSender();
  trial.fill = await pages[SENDER].evaluate(() => {
    const [record] = window.fortressSockets;
    const websocket = record.socket;
    const before = websocket.bufferedAmount;
    const ping = '{"type":"Ping"}'.padEnd(65536, ' ');
    // Populate Chromium's real send buffer while this fixture's TLS reader is paused.
    // WebSocket writes stay below the server's individual message limit.
    const messages = 96;
    for (let index = 0; index < messages; index++) websocket.send(ping);
    window.fortressPhysicalSenderGo = true;
    return { before, queued: websocket.bufferedAmount, messages, width: ping.length };
  });
  await mark([pages[RECIPIENT]], 'SenderGo');
  receipt.phase = 'await_sender_refusal';
  await wait([pages[SENDER]], 'SenderRefused', 1500);
  trial.queued = await pages[SENDER].evaluate(() => window.fortressSockets[0].socket.bufferedAmount);
  const { trigger, ...observed } = socket.snapshot(readTcpQueues());
  trial.observed = observed;
  receipt.phase = 'release_sender';
  await mark(pages, 'SenderRelease');
  socket.releaseSender();
  receipt.phase = 'await_sender_recovery';
  await wait(pages, 'Done', 2000);
}

function createPhysicalReceipt(held) {
  return { held, recipient: RECIPIENT, sender: SENDER, samples: [], senderTrial: null, phase: 'setup' };
}

function capturePhysicalFailure(sockets, receipt) {
  let queues;
  let queue_error;
  try {
    queues = readTcpQueues();
  } catch (error) {
    queue_error = String(error);
    queues = () => null;
  }
  const proxies = [...sockets].map(([page, socket]) => ({ page, ...socket.snapshot(queues) }));
  return structuredClone({ ...receipt, proxies, queue_error });
}

async function runPhysical(pages, sockets, receipt) {
  const { held, uuids } = receipt;
  receipt.phase = 'await_downstream_ready';
  const selected = sockets.get(RECIPIENT);
  if (!selected || sockets.size !== pages.length) throw new Error('legacy pressure requires one owned socket per browser');
  await wait(pages, 'Ready', 30000);
  const before = await Promise.all(pages.map(page => page.evaluate(() => JSON.parse(document.body.dataset.fortressPhysicalIdentity))));
  const predicting = [pages[RECIPIENT]];
  receipt.phase = 'predict';
  await mark(predicting, 'Predict');
  await wait(predicting, 'Predicted', 2000);
  receipt.phase = 'select_original_carrier';
  receipt.selectedAt = performance.now();
  const identity = uuids.map(uuid => uuid.replaceAll('-', ''));
  selected.arm(identity[RECIPIENT], identity[SENDER], before[RECIPIENT].session, held);
  await mark(predicting, 'Go');
  await mark(pages.slice(1), 'Go');
  const cutoff = performance.now() + 2000;
  while (!selected.observed()) {
    if (performance.now() > cutoff) throw new Error('legacy pressure did not observe the selected original relay carrier');
    await pause(5);
  }
  receipt.trigger = selected.snapshot(() => null).trigger;
  receipt.phase = 'sample_downstream';
  await mark(pages, 'Live');
  for (let index = 0; index < SAMPLES; index++) {
    if (index > 0) await pause(SAMPLE_INTERVAL_MS);
    const queues = readTcpQueues();
    const rows = [...sockets].map(([page, socket]) => {
      const { trigger, ...row } = socket.snapshot(queues);
      return { page, ...row };
    });
    receipt.samples.push({ at_ms: performance.now(), sockets: rows });
  }
  receipt.phase = 'await_held_endpoints';
  await wait(pages, 'Held', 2000);
  receipt.phase = 'release_downstream';
  if (held && pages.length === 2) await mark(pages, 'SenderCase');
  await mark(pages, 'Release');
  selected.release();
  if (held && pages.length === 2) await probeSender(pages, sockets.get(SENDER), receipt);
  receipt.phase = 'await_gameplay';
}

async function verifyPhysicalClosed(sockets) {
  const deadline = performance.now() + 3000;
  do {
    const connections = [...sockets].map(([page, socket]) => ({ page, ...socket.snapshot(() => null).closure }));
    if (connections.every(row => row.browser && row.upstream)) return connections;
    await pause(5);
  } while (performance.now() < deadline);
  throw new Error('legacy pressure proxy connection closure was not observed');
}

module.exports = { bindPhysical, capturePhysicalFailure, createPhysicalReceipt, openPhysicalSocket, runPhysical, verifyPhysicalClosed };
