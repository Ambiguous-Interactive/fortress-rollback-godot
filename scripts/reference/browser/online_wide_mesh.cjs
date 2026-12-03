const { boundedRoom } = require('./webrtc_watchdog.cjs');

function instrumentWideMesh(players) {
  const probe = { direct: {}, channels: {}, holdSignals: false, heldSignals: [] };
  window.fortressWideMesh = probe;
  const create = RTCPeerConnection.prototype.createDataChannel;
  RTCPeerConnection.prototype.createDataChannel = function(label, options) {
    const channel = create.call(this, label, options);
    if (channel.id !== 3) return channel;
    channel.addEventListener('message', event => {
      if (!event.isTrusted || !(event.data instanceof ArrayBuffer)) return;
      const packet = new Uint8Array(event.data);
      if (packet.length < 58 || packet.length > 1200 || packet[6] !== 3 || packet[7] !== 0
          || packet[54] !== 1 || packet[55] >= players || packet[56] !== players) return;
      const slot = packet[55];
      if (probe.original === channel && probe.holdValue) {
        const changed = packet.subarray(61 + 7 * players).indexOf(probe.holdValue);
        if (changed >= 0) {
          event.stopImmediatePropagation();
          const first = new DataView(packet.buffer).getInt32(44, true) + changed;
          if (probe.missingFrame === undefined || first < probe.missingFrame) probe.missingFrame = first;
          return;
        }
      }
      probe.direct[slot] = Array.from(packet, byte => byte.toString(16).padStart(2, '0')).join('');
      probe.channels[slot] = channel;
    });
    return channel;
  };
  const Socket = window.WebSocket;
  window.WebSocket = new Proxy(Socket, {
    construct(target, args, type) {
      const socket = Reflect.construct(target, args, type);
      const send = socket.send.bind(socket);
      socket.send = data => {
        if (!probe.holdSignals || typeof data !== 'string' || JSON.parse(data).type !== 'Signal') {
          send(data);
        } else {
          if (probe.heldSignals.length >= 64) throw new Error('wide mesh signaling hold exhausted');
          probe.heldSignals.push(() => send(data));
        }
      };
      return socket;
    },
  });
  probe.releaseSignals = () => {
    probe.holdSignals = false;
    for (const send of probe.heldSignals.splice(0)) send();
  };
}

async function runWideMesh({ pages, socketEndpoint, command, wait, resourceCounts }) {
  const all = action => Promise.all(pages.map(action));
  const keys = ['KeyD', 'KeyW', 'KeyA', 'KeyS'];
  const observe = () => all(page => page.evaluate(() => ({
    ...window.fortressOnline, direct: window.fortressWideMesh.direct,
    relay: window.fortressRelayReconnect.bySender,
    original_closed: window.fortressWideMesh.original?.readyState === 'closed',
    missing_frame: window.fortressWideMesh.missingFrame ?? -1,
  })));
  const start = index => ({ endpoint: socketEndpoint, name: 'Player ' + (index + 1), seats: pages.length });
  await command(pages[0], 'create', start(0));
  await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room);
  const room = await pages[0].evaluate(() => window.fortressOnline.room);
  await Promise.all(pages.slice(1).map((page, index) => command(page, 'join', { ...start(index + 1), room })));
  await all(page => wait(page, () => window.fortressOnline.ready_enabled));
  await all(page => command(page, 'ready'));
  await wait(pages[0], () => window.fortressOnline.start_enabled);
  await all((page, index) => page.keyboard.down(keys[index % keys.length]));
  await command(pages[0], 'start');
  await all(page => wait(page, count => window.fortressOnline.confirmed >= 24
    && Object.keys(window.fortressWideMesh.direct).length === count - 1
    && window.fortressOnline.mesh_observation.relay_peers.length === 0, 30000, pages.length));
  await all(page => command(page, 'pause_lobby', { observe_mesh_fault: true }));
  const before = await observe();
  await all((page, index) => page.evaluate(({ target, changed }) => {
    const probe = window.fortressWideMesh;
    probe.direct = {};
    window.fortressRelayReconnect.bySender = {};
    if (target >= 0) {
      probe.original = probe.channels[target];
      if (probe.original?.readyState !== 'open') throw new Error('selected direct channel is not open');
      probe.holdValue = changed;
      probe.holdSignals = true;
    }
  }, { target: index < 2 ? before[1 - index].slot : -1, changed: [8, 1][index] }));
  await Promise.all(pages.slice(0, 2).map(async (page, index) => {
    await page.keyboard.up(keys[index]);
    await page.keyboard.down(keys[index + 2]);
  }));
  await all(page => command(page, 'resume_lobby'));
  await Promise.all(pages.slice(0, 2).map((page, index) => wait(page, slot =>
    window.fortressWideMesh.missingFrame !== undefined
    && window.fortressOnline.mesh_observation.predicted_inputs[slot] >= window.fortressWideMesh.missingFrame,
  5000, before[1 - index].slot)));
  await pages[0].evaluate(() => window.fortressWideMesh.original.close());
  await Promise.all(pages.slice(0, 2).map((page, index) => {
    return wait(page, expected => window.fortressWideMesh.original.readyState === 'closed'
      && window.fortressOnline.confirmed >= expected.confirmed && window.fortressOnline.restores > expected.restores
      && window.fortressRelayReconnect.bySender[expected.uuid.replaceAll('-', '')]
      && window.fortressOnline.mesh_observation.relay_peers.includes(expected.uuid), 30000,
    { uuid: before[1 - index].uuid, confirmed: before[index].confirmed + 12, restores: before[index].restores });
  }));
  const during = await observe();
  await all(page => page.evaluate(() => {
    window.fortressWideMesh.direct = {};
    window.fortressWideMesh.releaseSignals();
  }));
  await all((page, index) => wait(page, expected => window.fortressOnline.confirmed >= expected.confirmed
    && Object.keys(window.fortressWideMesh.direct).length === expected.count - 1
    && window.fortressOnline.mesh_observation.relay_peers.length === 0, 30000,
  { count: pages.length, confirmed: during[index].confirmed + 12 }));
  await all(page => command(page, 'pause_lobby'));
  const after = await observe();
  await all(page => command(page, 'leave'));
  await all(page => wait(page, () => window.fortressOnline.state === 'offline'
    && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)
    && window.fortressResources.channels.every(channel => channel.readyState === 'closed')
    && window.fortressResources.connections.every(connection => connection.connectionState === 'closed')));
  const teardown = await all(page => page.evaluate(resourceCounts));
  return { passed: true, before, during, after, teardown };
}

module.exports = { instrumentWideMesh, runWideMesh: options => boundedRoom(() => runWideMesh(options), 120000, 'online wide mesh') };
