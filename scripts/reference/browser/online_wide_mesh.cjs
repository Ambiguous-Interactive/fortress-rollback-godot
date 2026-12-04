const { boundedRoom } = require('./webrtc_watchdog.cjs');

function instrumentWideMesh(players, observeRepair) {
  const probe = { direct: {}, channels: {}, holdSignals: false, heldSignals: [], silentDrops: 0 };
  window.fortressWideMesh = probe;
  if (observeRepair) {
    probe.restores = 0;
    probe.repairOrder = 0;
    probe.recordLoad = (frame, restores) => {
      probe.restores = restores;
      if (probe.repairArmed && frame === probe.missingFrame)
        probe.repairLoad ??= { order: ++probe.repairOrder, frame, restores };
    };
  }
  const create = RTCPeerConnection.prototype.createDataChannel;
  RTCPeerConnection.prototype.createDataChannel = function(label, options) {
    const channel = create.call(this, label, options);
    if (channel.id !== 3) return channel;
    channel.addEventListener('message', event => {
      if (!event.isTrusted || !(event.data instanceof ArrayBuffer)) return;
      const packet = new Uint8Array(event.data);
      const gameplay = packet.length >= 58 && packet.length <= 1200 && packet[6] === 3 && packet[7] === 0
        && packet[54] === 1 && packet[55] < players && packet[56] === players;
      if (channel === probe.silentChannel) {
        if (gameplay) probe.silentDrops++;
        event.stopImmediatePropagation();
        return;
      }
      if (!gameplay) return;
      const slot = packet[55];
      const wire = Array.from(packet, byte => byte.toString(16).padStart(2, '0')).join('');
      probe.direct[slot] = wire;
      probe.channels[slot] = channel;
      if (slot === probe.holdSlot && (probe.original === undefined || probe.original === channel)) {
        const changed = packet.subarray(61 + 7 * players).indexOf(probe.holdValue);
        if (changed >= 0) {
          probe.original = channel;
          event.stopImmediatePropagation();
          const first = new DataView(packet.buffer).getInt32(44, true) + changed;
          if (probe.missingFrame === undefined || first < probe.missingFrame) {
            probe.missingFrame = first;
            probe.missingWire = wire;
          }
        }
      }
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

async function runWideMesh({ pages, socketEndpoint, command, wait, resourceCounts, silent, inputBoundary = 0 }) {
  const all = action => Promise.all(pages.map(action));
  const verifyRepairCarrier = silent || pages.length === 2;
  const keys = ['KeyD', 'KeyW', 'KeyA', 'KeyS'];
  const observe = () => all(page => page.evaluate(() => ({
    ...window.fortressOnline, direct: window.fortressWideMesh.direct,
    relay: window.fortressRelayReconnect.bySender,
    repair_relay: window.fortressRelayReconnect.repairRelay,
    repair_load: window.fortressWideMesh.repairLoad,
    later_relay: window.fortressRelayReconnect.laterRelay,
    original_closed: window.fortressWideMesh.original?.readyState === 'closed',
    original_open: window.fortressWideMesh.original?.readyState === 'open',
    silent_drops: window.fortressWideMesh.silentDrops,
    replacement: window.fortressWideMesh.channels[window.fortressWideMesh.targetSlot]?.readyState === 'open'
      && window.fortressWideMesh.channels[window.fortressWideMesh.targetSlot] !== window.fortressWideMesh.original,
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
  const slots = await all(page => page.evaluate(() => window.fortressOnline.slot));
  await pages[0].evaluate(donor => {
    // Hold the donor's first non-neutral input, before later frontiers fill the prediction window.
    window.fortressWideMesh.holdSlot = donor;
    window.fortressWideMesh.holdValue = 4;
  }, slots[1]);
  await all((page, index) => page.keyboard.down(keys[index % keys.length]));
  await command(pages[0], 'start');
  await all(page => wait(page, count => window.fortressOnline.state === 'playing'
    && Object.keys(window.fortressWideMesh.direct).length === count - 1
    && window.fortressOnline.mesh_observation.relay_peers.length === 0, 30000, pages.length));
  await wait(pages[0], donor => window.fortressWideMesh.missingFrame !== undefined
    && window.fortressOnline.confirmed < window.fortressWideMesh.missingFrame
    && window.fortressOnline.mesh_observation.predicted_inputs[donor] >= window.fortressWideMesh.missingFrame, 5000, slots[1]);
  const before = await observe();
  await all((page, index) => page.evaluate(({ target, holdSignals }) => {
    const probe = window.fortressWideMesh;
    probe.direct = {};
    window.fortressRelayReconnect.bySender = {};
    if (target >= 0) {
      probe.original = probe.channels[target];
      if (probe.original?.readyState !== 'open') throw new Error('selected direct channel is not open');
      probe.targetSlot = target;
      probe.holdSignals = holdSignals;
    }
  }, { target: index < 2 ? slots[1 - index] : -1, holdSignals: !silent }));
  const correction = await pages[0].evaluate(({ donor, donorUuid, silence, verifyCarrier }) => {
    const probe = window.fortressWideMesh;
    const state = window.fortressOnline;
    const missing = probe.missingFrame;
    const predicted = state.mesh_observation.predicted_inputs[donor];
    if (probe.original.readyState !== 'open' || !(state.confirmed < missing && missing <= predicted)) {
      throw new Error('selected peer must still be predicting when the direct fault starts');
    }
    if (verifyCarrier) {
      window.fortressRelayReconnect.repairFrame = missing;
      window.fortressRelayReconnect.repairSender = donorUuid.replaceAll('-', '');
    }
    if (probe.recordLoad) {
      probe.repairArmed = true;
      window.fortressRelayReconnect.stampRepair = () => ({
        order: ++probe.repairOrder, restores: probe.restores, original_channel: probe.original.readyState,
      });
    }
    if (silence) probe.silentChannel = probe.original;
    else probe.original.close();
    return { index: 0, missing, predicted, wire: probe.missingWire, confirmed: state.confirmed, restores: probe.restores ?? state.restores };
  }, { donor: slots[1], donorUuid: before[1].uuid, silence: silent, verifyCarrier: verifyRepairCarrier });
  await Promise.all(pages.slice(0, 2).map((page, index) => {
    const requireCorrection = index === correction.index;
    const confirmed = Math.max(24, before[index].confirmed + 12, requireCorrection ? correction.predicted + 1 : 0);
    return wait(page, expected => window.fortressWideMesh.original.readyState === expected.channel
      && window.fortressOnline.confirmed >= expected.confirmed
      && (!expected.requireCorrection || (window.fortressOnline.restores > expected.restores
        && (!expected.verifyCarrier || window.fortressRelayReconnect.repairRelay)
        && (expected.channel === 'closed' || window.fortressRelayReconnect.laterRelay)))
      && window.fortressRelayReconnect.bySender[expected.uuid.replaceAll('-', '')]
      && window.fortressOnline.mesh_observation.relay_peers.includes(expected.uuid), 30000,
    { uuid: before[1 - index].uuid, confirmed, restores: correction.restores, requireCorrection, verifyCarrier: pages.length === 2, channel: silent ? 'open' : 'closed' });
  }));
  await all(page => wait(page, () => window.fortressOnline.confirmed >= 24));
  const during = await observe();
  if (silent) await pages[0].evaluate(() => window.fortressWideMesh.original.close());
  await all(page => page.evaluate(() => {
    window.fortressWideMesh.direct = {};
    window.fortressWideMesh.releaseSignals();
  }));
  await all((page, index) => wait(page, expected => window.fortressOnline.confirmed >= expected.confirmed
    && Object.keys(window.fortressWideMesh.direct).length === expected.count - 1
    && window.fortressOnline.mesh_observation.relay_peers.length === 0, 30000,
  { count: pages.length, confirmed: Math.max(inputBoundary + 1, during[index].confirmed + 12) }));
  await all(page => command(page, 'pause_lobby'));
  const after = await observe();
  await all(page => command(page, 'leave'));
  await all(page => wait(page, () => window.fortressOnline.state === 'offline'
    && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)
    && window.fortressResources.channels.every(channel => channel.readyState === 'closed')
    && window.fortressResources.connections.every(connection => connection.connectionState === 'closed')));
  const teardown = await all(page => page.evaluate(resourceCounts));
  return { passed: true, before, correction, during, after, teardown };
}

module.exports = { instrumentWideMesh, runWideMesh: options => boundedRoom(() => runWideMesh(options), 120000, 'online wide mesh') };
