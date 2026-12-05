const { once } = require('node:events');
const { readFile } = require('node:fs/promises');
const { boundedRoom } = require('./webrtc_watchdog.cjs');

function instrumentRelayReconnect(decodeDelivery) {
  const socketType = window.WebSocket;
  const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
  const gate = { hold: false, held: [], captured: null, captureAfterFrame: -1, discardAfterFrame: null, admittedThroughFrame: -1,
    bySender: {}, bypass: false, deliveries: 0 };
  window.fortressRelayReconnect = gate;
  gate.deliver = (socket, carrier) => {
    const bytes = Uint8Array.from(carrier.match(/../g), value => parseInt(value, 16));
    gate.bypass = true;
    try { socket.dispatchEvent(new MessageEvent('message', { data: bytes.buffer })); }
    finally { gate.bypass = false; }
  };
  gate.injectStale = () => {
    const carrier = gate.staleCarrier;
    const socket = window.fortressResources.websockets.at(-1);
    if (!carrier || socket.readyState !== WebSocket.OPEN) return '';
    gate.staleCarrier = null;
    gate.deliver(socket, carrier);
    return carrier;
  };
  gate.coversFrame = (frame, senders) => {
    const covering = new Set();
    for (const row of gate.held) {
      if (row.start <= frame && frame < row.end) covering.add(row.from);
    }
    return covering.size === senders;
  };
  window.WebSocket = new Proxy(socketType, {
    construct(target, args, type) {
      const socket = Reflect.construct(target, args, type);
      gate.admittedThroughFrame = -1;
      socket.addEventListener('message', event => {
        if (gate.bypass || !(event.data instanceof ArrayBuffer)) return;
        const room = window.fortressOnline;
        if (!room?.uuid || !room.session_id) return;
        const recipient = room.uuid.replaceAll('-', '');
        const bytes = new Uint8Array(event.data);
        if (bytes.length > 2048) return;
        const delivery = decodeDelivery(bytes);
        const envelope = delivery?.envelope;
        if (!envelope || envelope.length < 111 || hex(envelope.subarray(0, 5)) !== '4653523101'
            || hex(envelope.subarray(5, 21)) !== room.session_id || hex(envelope.subarray(37, 53)) !== recipient
            || envelope[63] !== 3 || envelope[64] !== 0) return;
        const body = new DataView(envelope.buffer, envelope.byteOffset + 57 + 44);
        const start = body.getInt32(0, true);
        const end = start + body.getUint16(8, true);
        if (gate.discardAfterFrame !== null && end > gate.discardAfterFrame + 1) {
          event.stopImmediatePropagation();
          return;
        }
        const row = { carrier: hex(bytes), envelope: hex(envelope), from: delivery.from, epoch: delivery.epoch, seq: delivery.seq };
        if (end > gate.captureAfterFrame + 1) gate.captured ??= row;
        if (!gate.observeInput) gate.bySender[row.from] ??= row;
        else if (event.isTrusted) {
          gate.bySender[row.from] = row;
          gate.observeInput(row, start, end);
        }
        gate.deliveries++;
        if (!gate.hold) {
          gate.admittedThroughFrame = Math.max(gate.admittedThroughFrame, end - 1);
          if (event.isTrusted && row.from === gate.repairSender) {
            if (start <= gate.repairFrame && gate.repairFrame < end && !gate.repairRelay) {
              const repair = gate.stampRepair ? { ...row, arrival: gate.stampRepair() } : row;
              if (gate.repairCarriers) {
                if (gate.repairCarriers.length === 128) throw new Error('relay repair carrier inventory exhausted');
                gate.repairCarriers.push(repair);
              } else gate.repairRelay = repair;
            }
            if (start > gate.repairFrame) gate.laterRelay ??= row;
          }
          return;
        }
        event.stopImmediatePropagation();
        if (gate.held.length === 128) throw new Error('relay input hold exhausted');
        gate.held.push({ socket, from: row.from, carrier: row.carrier, start, end });
      });
      return socket;
    },
  });
}

async function runRelayReconnect({ pages, proxyPairs, socketEndpoint, command, wait, resourceCounts }) {
  const all = (kind, options) => Promise.all(pages.map(page => command(page, kind, options)));
  const selectedPage = pages[0];
  const keys = ['KeyD', 'KeyW', 'KeyA', 'KeyS'];
  const move = action => Promise.all(pages.map((page, index) => page.keyboard[action](keys[index % keys.length])));
  const observeSeat = page => page.evaluate(() => ({
    ...window.fortressOnline, wire: window.fortressRelayReconnect.captured, wires: window.fortressRelayReconnect.bySender,
    deliveries: window.fortressRelayReconnect.deliveries,
  }));
  const observe = () => Promise.all(pages.map(observeSeat));
  const closed = page => wait(page, () => window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED));
  const oldSocketClosed = page => wait(page, () => window.fortressResources.websockets[0]?.readyState === WebSocket.CLOSED);
  const startRoom = async (hold) => {
    await Promise.all(pages.map(page => page.evaluate(holding => {
      const gate = window.fortressRelayReconnect;
      gate.hold = holding;
      gate.captured = null;
      gate.bySender = {};
      gate.deliveries = 0;
    }, hold)));
    const options = index => ({ endpoint: socketEndpoint + '?seat=' + index, name: 'Player ' + (index + 1), relay: true, seats: pages.length });
    await command(pages[0], 'create', options(0));
    await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room !== '');
    const room = await pages[0].evaluate(() => window.fortressOnline.room);
    await Promise.all(pages.slice(1).map((page, index) => command(page, 'join', { ...options(index + 1), room })));
    await Promise.all(pages.map(page => wait(page, () => window.fortressOnline.ready_enabled)));
    await Promise.all(pages.map((page, index) => command(page, 'ready', { record_replay: hold && pages.length === 8 && index === 0 })));
    await wait(pages[0], () => window.fortressOnline.start_enabled);
    await move('down');
    await command(pages[0], 'start');
  };
  const confirmed = () => Promise.all(pages.map(page => wait(page, count => window.fortressOnline.state === 'playing'
    && window.fortressOnline.confirmed >= 24 && Object.keys(window.fortressRelayReconnect.bySender).length === count - 1, 90000, pages.length)));
  await startRoom(false);
  await confirmed();
  // All other seats keep servicing liveness while the interrupted seat is sampled.
  const survivors = await Promise.all(pages.slice(1).map(observeSeat));
  await selectedPage.evaluate(() => { window.fortressRestartFault.pressure = true; });
  await wait(selectedPage, () => window.fortressOnline.relay_boundary.pending_packets > 0);
  await command(selectedPage, 'pause_lobby');
  const before = [await observeSeat(selectedPage), ...survivors];
  const owned = [...proxyPairs];
  const selected = owned.find(pair => pair.requestUrl === '/v3/ws?seat=0');
  if (owned.length !== pages.length || !selected || pages.some((_, index) => !owned.some(pair => pair.requestUrl === '/v3/ws?seat=' + index)))
    throw new Error('relay room must own one live signaling connection per seat');
  selected.socket.destroy();
  selected.upstream.destroy();
  await oldSocketClosed(selectedPage);
  await command(selectedPage, 'resume_lobby');
  await wait(pages[0], () => window.fortressOnline.state === 'failed');
  await pages[0].evaluate(() => { window.fortressRestartFault.pressure = false; });
  await command(pages[0], 'reconnect_seat');
  await wait(pages[0], () => Object.keys(window.fortressOnline.reconnect).length > 0);
  const reconnect = await pages[0].evaluate(() => window.fortressOnline.reconnect);
  if (reconnect.uuid !== before[0].uuid || reconnect.room_id !== before[0].room_id)
    throw new Error('the pinned server did not reconnect the original seat: ' + JSON.stringify(reconnect));
  await Promise.all(pages.map(async page => {
    await oldSocketClosed(page);
    // The browser closes the socket before the SDK poll clears its room.
    await wait(page, () => window.fortressOnline.state === 'failed'
      && window.fortressOnline.room === '' && window.fortressOnline.room_id === '');
  }));
  const terminal = await observe();
  await all('ready');
  await command(pages[0], 'start');
  await pages[0].evaluate(carrier => {
    window.fortressRelayReconnect.deliver(window.fortressResources.websockets[0], carrier);
  }, before[0].wire.carrier);
  // A fresh SDK connection can rejoin the room, but the old application match stays retired.
  await command(pages[0], 'close_reconnect');
  await wait(pages[0], () => !window.fortressOnline.reconnect_observer_active);
  await Promise.all(pages.map(closed));
  const retired = await observe();
  const oldResources = await Promise.all(pages.map(page => page.evaluate(resourceCounts)));
  await move('up');
  await all('leave');
  await Promise.all(pages.map(page => wait(page, () => window.fortressOnline.state === 'offline')));

  await startRoom(true);
  await Promise.all(pages.map(page => wait(page, count => window.fortressOnline.predicted_frame >= 2 && window.fortressOnline.prediction_save
    && window.fortressRelayReconnect.coversFrame(window.fortressOnline.predicted_frame, count - 1), 90000, pages.length)));
  await command(selectedPage, 'pause_lobby');
  const prediction = await observe();
  await pages[0].evaluate(carrier => {
    window.fortressRelayReconnect.staleCarrier = carrier;
  }, before[0].wire.carrier);
  await command(pages[0], 'poll_relay_sample');
  const stale = await pages[0].evaluate(() => window.fortressOnline.relay_sample);
  const released = await Promise.all(pages.map(page => page.evaluate(() => {
    const gate = window.fortressRelayReconnect;
    const held = gate.held.splice(0);
    for (const row of held) gate.deliver(row.socket, row.carrier);
    return held.map(row => row.carrier);
  })));
  await command(selectedPage, 'resume_lobby');
  // Require correction while new relay inputs still wait. A later live retry cannot supply this proof.
  await Promise.all(pages.map((page, index) => wait(page, before => window.fortressRelayReconnect.hold
    && window.fortressOnline.restores > before.restores && window.fortressOnline.prediction_save !== before.prediction_save,
  30000, { restores: prediction[index].restores, prediction_save: prediction[index].prediction_save })));
  const corrected = await observe();
  await Promise.all(pages.map(page => page.evaluate(() => {
    const gate = window.fortressRelayReconnect;
    gate.hold = false;
    for (const row of gate.held.splice(0)) gate.deliver(row.socket, row.carrier);
  })));
  await confirmed();
  const fresh = await observe();
  let recording;
  if (pages.length === 8) {
    await command(selectedPage, 'finish_replay');
    await wait(selectedPage, () => window.fortressOnline.replay_captured && window.fortressOnline.replay_enabled);
    const peers = await observe();
    const [download] = await Promise.all([selectedPage.waitForEvent('download', { timeout: 10000 }), command(selectedPage, 'replay')]);
    recording = { filename: download.suggestedFilename(), hex: (await readFile(await download.path())).toString('hex'),
      peers: peers.map(({ inputs, slot, frame, session_id, replay_captured }) => ({ inputs, slot, frame, session_id, replay_captured })) };
  }
  await move('up');
  await all('leave');
  await Promise.all(pages.map(closed));
  const teardown = await Promise.all(pages.map(page => page.evaluate(resourceCounts)));
  await boundedRoom(() => Promise.all(Array.from(proxyPairs, pair =>
    pair.upstream.closed ? null : once(pair.upstream, 'close'))), 5000, 'relay proxy shutdown');
  if (proxyPairs.size) throw new Error('relay restart left signaling proxy connections open');
  if (recording) {
    await command(selectedPage, 'watch_replay');
    const [chooser] = await Promise.all([selectedPage.waitForEvent('filechooser', { timeout: 10000 }),
      command(selectedPage, 'viewer_control', { button: 'Open replay' })]);
    await chooser.setFiles({ name: recording.filename, mimeType: 'application/octet-stream', buffer: Buffer.from(recording.hex, 'hex') });
    await wait(selectedPage, () => window.fortressOnline.viewer.frames > 0);
    recording.opened = await selectedPage.evaluate(() => window.fortressOnline.viewer);
    await selectedPage.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    const canvas = await selectedPage.locator('canvas').screenshot({ scale: 'css' });
    recording.pixels = await selectedPage.evaluate(async ({ data, points }) => {
      const bitmap = await createImageBitmap(await (await fetch('data:image/png;base64,' + data)).blob());
      const scratch = new OffscreenCanvas(bitmap.width, bitmap.height);
      const context = scratch.getContext('2d');
      context.drawImage(bitmap, 0, 0);
      return points.map(([x, y]) => [...context.getImageData(Math.floor(x * bitmap.width), Math.floor(y * bitmap.height), 1, 1).data]);
    }, { data: canvas.toString('base64'), points: recording.opened.draw_positions });
    await command(selectedPage, 'viewer_control', { button: 'Play' });
    await wait(selectedPage, () => window.fortressOnline.viewer.message.startsWith('Replay complete.'));
    recording.completed = await selectedPage.evaluate(() => window.fortressOnline.viewer);
  }
  return { passed: true, before, reconnect, terminal, retired, oldResources, prediction, stale, released, corrected, fresh, teardown, recording };
}

module.exports = { instrumentRelayReconnect, runRelayReconnect };
