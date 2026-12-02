const { once } = require('node:events');
const { boundedRoom } = require('./webrtc_watchdog.cjs');

function instrumentRelayReconnect(decodeDelivery) {
  const socketType = window.WebSocket;
  const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
  const gate = { hold: false, held: [], captured: null, bypass: false, deliveries: 0 };
  window.fortressRelayReconnect = gate;
  gate.deliver = (socket, carrier) => {
    const bytes = Uint8Array.from(carrier.match(/../g), value => parseInt(value, 16));
    gate.bypass = true;
    try { socket.dispatchEvent(new MessageEvent('message', { data: bytes.buffer })); }
    finally { gate.bypass = false; }
  };
  window.WebSocket = new Proxy(socketType, {
    construct(target, args, type) {
      const socket = Reflect.construct(target, args, type);
      socket.addEventListener('message', event => {
        if (gate.bypass || !(event.data instanceof ArrayBuffer)) return;
        const room = window.fortressOnline;
        if (!room?.uuid || !room.session_id) return;
        const recipient = room.uuid.replaceAll('-', '');
        const bytes = new Uint8Array(event.data);
        if (bytes.length > 2048) return;
        const delivery = decodeDelivery(bytes);
        const envelope = delivery?.envelope;
        if (!envelope || envelope.length < 89 || hex(envelope.subarray(0, 5)) !== '4653523101'
            || hex(envelope.subarray(5, 21)) !== room.session_id || hex(envelope.subarray(37, 53)) !== recipient
            || envelope[63] !== 3 || envelope[64] !== 0) return;
        const row = { carrier: hex(bytes), envelope: hex(envelope), from: delivery.from, epoch: delivery.epoch, seq: delivery.seq };
        gate.captured = row;
        gate.deliveries++;
        if (!gate.hold) return;
        event.stopImmediatePropagation();
        if (gate.held.length === 128) throw new Error('relay input hold exhausted');
        gate.held.push({ socket, ...row });
      });
      return socket;
    },
  });
}

async function runRelayReconnect({ pages, proxyPairs, socketEndpoint, command, wait, resourceCounts }) {
  const both = (kind, options) => Promise.all(pages.map(page => command(page, kind, options)));
  const observe = () => Promise.all(pages.map(page => page.evaluate(() => ({
    ...window.fortressOnline, wire: window.fortressRelayReconnect.captured, deliveries: window.fortressRelayReconnect.deliveries,
  }))));
  const closed = page => wait(page, () => window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED));
  const startRoom = async (hold) => {
    await Promise.all(pages.map(page => page.evaluate(holding => {
      const gate = window.fortressRelayReconnect;
      gate.hold = holding;
      gate.captured = null;
      gate.deliveries = 0;
    }, hold)));
    await command(pages[0], 'create', { endpoint: socketEndpoint + '?seat=0', name: 'Creator', relay: true });
    await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room !== '');
    const room = await pages[0].evaluate(() => window.fortressOnline.room);
    await command(pages[1], 'join', { endpoint: socketEndpoint + '?seat=1', name: 'Joiner', relay: true, room });
    await Promise.all(pages.map(page => wait(page, () => window.fortressOnline.ready_enabled)));
    await both('ready');
    await wait(pages[0], () => window.fortressOnline.start_enabled);
    await Promise.all([pages[0].keyboard.down('KeyD'), pages[1].keyboard.down('KeyW')]);
    await command(pages[0], 'start');
  };
  const confirmed = () => Promise.all(pages.map(page => wait(page, () => window.fortressOnline.state === 'playing'
    && window.fortressOnline.confirmed >= 24 && window.fortressRelayReconnect.captured !== null, 90000)));
  await startRoom(false);
  await confirmed();
  await pages[0].evaluate(() => { window.fortressRestartFault.pressure = true; });
  await wait(pages[0], () => window.fortressOnline.relay_boundary.pending_packets > 0);
  await both('pause_lobby');
  const before = await observe();
  const owned = [...proxyPairs];
  const selected = owned.find(pair => pair.requestUrl === '/v3/ws?seat=0');
  if (owned.length !== 2 || !selected || !owned.some(pair => pair.requestUrl === '/v3/ws?seat=1'))
    throw new Error('relay room must own one live signaling connection per seat');
  selected.socket.destroy();
  selected.upstream.destroy();
  await closed(pages[0]);
  await both('resume_lobby');
  await wait(pages[0], () => window.fortressOnline.state === 'failed');
  await pages[0].evaluate(() => { window.fortressRestartFault.pressure = false; });
  await command(pages[0], 'reconnect_seat');
  await wait(pages[0], () => Object.keys(window.fortressOnline.reconnect).length > 0);
  const reconnect = await pages[0].evaluate(() => window.fortressOnline.reconnect);
  if (reconnect.uuid !== before[0].uuid || reconnect.room_id !== before[0].room_id)
    throw new Error('the pinned server did not reconnect the original seat: ' + JSON.stringify(reconnect));
  await wait(pages[1], () => window.fortressOnline.state === 'failed');
  await closed(pages[1]);
  const terminal = await observe();
  await both('ready');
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
  await Promise.all([pages[0].keyboard.up('KeyD'), pages[1].keyboard.up('KeyW')]);
  await both('leave');
  await Promise.all(pages.map(page => wait(page, () => window.fortressOnline.state === 'offline')));

  await startRoom(true);
  await Promise.all(pages.map(page => wait(page, () => window.fortressOnline.predicted_frame >= 2 && window.fortressOnline.prediction_save
    && window.fortressRelayReconnect.held.length > 0, 90000)));
  await both('pause_lobby');
  const prediction = await observe();
  await pages[0].evaluate(carrier => {
    const socket = window.fortressResources.websockets.at(-1);
    if (socket.readyState !== WebSocket.OPEN) throw new Error('fresh SDK socket closed before old input reached it');
    window.fortressRelayReconnect.deliver(socket, carrier);
  }, before[0].wire.carrier);
  await command(pages[0], 'poll_relay_sample');
  const stale = await pages[0].evaluate(() => window.fortressOnline.relay_sample);
  const released = await Promise.all(pages.map(page => page.evaluate(() => {
    const gate = window.fortressRelayReconnect;
    const held = gate.held.splice(0);
    for (const row of held) gate.deliver(row.socket, row.carrier);
    return held.map(row => row.carrier);
  })));
  await both('resume_lobby');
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
  await both('pause_lobby');
  const fresh = await observe();
  await Promise.all([pages[0].keyboard.up('KeyD'), pages[1].keyboard.up('KeyW')]);
  await both('leave');
  await Promise.all(pages.map(closed));
  const teardown = await Promise.all(pages.map(page => page.evaluate(resourceCounts)));
  await boundedRoom(() => Promise.all(Array.from(proxyPairs, pair =>
    pair.upstream.closed ? null : once(pair.upstream, 'close'))), 5000, 'relay proxy shutdown');
  if (proxyPairs.size) throw new Error('relay restart left signaling proxy connections open');
  return { passed: true, before, reconnect, terminal, retired, oldResources, prediction, stale, released, corrected, fresh, teardown };
}

module.exports = { instrumentRelayReconnect, runRelayReconnect };
