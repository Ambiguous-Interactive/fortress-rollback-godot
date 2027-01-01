const { observeMeshSuspension } = require('./online_mesh_suspension.cjs');
const { boundedRoom } = require('./webrtc_watchdog.cjs');

// Mirrors Lobby.LARGE_MESH_PAIR_RECOVERY_MS (30 s, three attempts), the SDK
// pair_recovery_retry_msec (0.5 s before each attempt) and
// Fallback.Options.restore_after_us (1 s) in the GDScript example.
const WIDE_MESH_RECOVERY = Object.freeze({
  attempt_ms: 30000,
  retry_ms: 500,
  attempts: 3,
  restore_grace_ms: 1000,
  release_wait_ms: (30000 + 500) * 3 + 1000,
  four_seat_wait_ms: 30000,
  room_timeout_ms: 180000,
});

function instrumentWideMesh(players, observeRepair, exactRepair, observeRoutes = false) {
  const probe = { direct: {}, channels: {}, holdSignals: false, heldSignals: [], silentDrops: 0 };
  probe.pageToken = globalThis.crypto?.randomUUID?.() ?? `${Date.now()}:${Math.random()}`;
  window.fortressWideMesh = probe;
  const channelIds = new WeakMap();
  let channelCount = 0;
  probe.channelIds = () => Object.fromEntries(Object.entries(probe.channels).map(([slot, channel]) => [slot, channelIds.get(channel)]));
  probe.exactRepair = exactRepair;
  if (observeRoutes) {
    const firstActivations = new Map();
    const firstAfterDirect = new Map();
    let fault;
    let order = 0;
    const stamp = () => ({ page_us: Math.floor(performance.now() * 1000), order: ++order });
    const channelState = channel => channel && { id: channelIds.get(channel), state: channel.readyState };
    probe.recordRelayActivation = row => {
      const slot = row.remote_slot;
      if (!Number.isInteger(slot) || slot < 0 || slot >= players || slot === row.local_slot) return;
      const channel = probe.channels[slot];
      const first = !firstActivations.has(slot);
      const afterDirect = channel && !firstAfterDirect.has(slot);
      if (!first && !afterDirect) return;
      const entry = { ...row, ...stamp(), last_gameplay_channel: channelState(channel) };
      if (first) firstActivations.set(slot, entry);
      if (afterDirect) firstAfterDirect.set(slot, entry);
    };
    probe.recordFault = (localSlot, remoteSlot, action) => {
      fault ??= { local_slot: localSlot, remote_slot: remoteSlot, action, ...stamp(), channel: channelState(probe.original) };
    };
    probe.routeTrace = () => ({ time_origin_ms: performance.timeOrigin,
      first_activations: [...firstActivations.values()], first_after_direct: [...firstAfterDirect.values()], fault });
  }
  if (observeRepair) {
    probe.restores = 0;
    probe.repairOrder = 0;
    if (exactRepair) {
      probe.recordRelayRepair = (wire, input, carrier, wasAbsent) => {
        const gate = window.fortressRelayReconnect;
        const matches = gate.repairCarriers.filter(row => row.carrier === carrier && row.envelope.slice(114) === wire);
        if (matches.length !== 1) throw new Error('accepted repair does not identify one private carrier');
        gate.repairRelay = { ...matches[0], accepted: { order: ++probe.repairOrder, wire, input, was_absent: wasAbsent } };
        gate.repairCarriers = null;
      };
    }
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
    channelIds.set(channel, ++channelCount);
    channel.addEventListener('message', event => {
      if (!event.isTrusted || !(event.data instanceof ArrayBuffer)) return;
      const packet = new Uint8Array(event.data);
      const gameplay = packet.length >= 58 && packet.length <= 1200 && packet[6] === 3 && packet[7] === 0
        && packet[54] === 1 && packet[55] < players && packet[56] === players;
      if (channel === probe.silentChannel) {
        if (gameplay) probe.silentDrops++;
        probe.observePacket?.(channel, packet, 'dropped');
        event.stopImmediatePropagation();
        return;
      }
      probe.observePacket?.(channel, packet, 'received');
      if (!gameplay) return;
      const slot = packet[55];
      const wire = Array.from(packet, byte => byte.toString(16).padStart(2, '0')).join('');
      probe.direct[slot] = wire;
      probe.channels[slot] = channel;
      if (probe.observeInput) {
        const header = new DataView(packet.buffer);
        const start = header.getInt32(44, true);
        probe.observeInput(slot, wire, start, start + header.getUint16(52, true));
      }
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
  probe.sample = (evidence = probe.suspension?.after(), includeTrace = true) => ({
    ...window.fortressOnline,
    ...(evidence ?? { direct: probe.direct, relay: window.fortressRelayReconnect.bySender }),
    page_token: probe.pageToken,
    direct_channels: window.fortressWideMesh.channelIds(),
    direct_fence: window.fortressWideMesh.directFence,
    repair_relay: window.fortressRelayReconnect.repairRelay,
    repair_load: window.fortressWideMesh.repairLoad,
    later_relay: window.fortressRelayReconnect.laterRelay,
    original_closed: window.fortressWideMesh.original?.readyState === 'closed',
    original_open: window.fortressWideMesh.original?.readyState === 'open',
    silent_drops: window.fortressWideMesh.silentDrops,
    suspension_sample: probe.suspension?.snapshot(includeTrace),
    replacement: window.fortressWideMesh.channels[window.fortressWideMesh.targetSlot]?.readyState === 'open'
      && window.fortressWideMesh.channels[window.fortressWideMesh.targetSlot] !== window.fortressWideMesh.original,
    missing_frame: window.fortressWideMesh.missingFrame ?? -1,
    route_trace: probe.routeTrace?.(),
  });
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

async function runWideMesh({ pages, socketEndpoint, command, wait, resourceCounts, silent, inputBoundary = 0, receiver = 0, exactRepair = false, suspensionRole, suspend }) {
  const all = action => Promise.all(pages.map(action));
  if (silent && (receiver === null || suspensionRole)) throw new Error('silent wide mesh requires a fault receiver');
  const verifyRepairCarrier = silent || pages.length === 2 || exactRepair;
  const donor = receiver === null ? null : 1 - receiver;
  const keys = receiver === 1 ? ['KeyW', 'KeyD', 'KeyA', 'KeyS'] : ['KeyD', 'KeyW', 'KeyA', 'KeyS'];
  const observe = () => all(page => page.evaluate(() => window.fortressWideMesh.sample()));
  const refreshInputs = async samples => {
    const histories = await all((page, index) => {
      const sample = samples[index];
      return page.evaluate(function phaseInputs(expected) {
        const state = window.fortressOnline;
        if (!state || state.state !== 'playing' || state.room !== expected.room || state.room_id !== expected.room_id
            || state.game_lifetime !== expected.game_lifetime || state.session_id !== expected.session_id) return null;
        return state.inputs;
      }, { room: sample.room, room_id: sample.room_id, game_lifetime: sample.game_lifetime, session_id: sample.session_id });
    });
    for (const [index, sample] of samples.entries()) {
      const inputs = histories[index];
      if (!Array.isArray(inputs) || !Number.isInteger(sample.confirmed) || inputs.length <= sample.confirmed)
        throw new Error('wide mesh input history did not cover the phase sample');
      sample.inputs = inputs;
    }
  };
  const start = index => ({ endpoint: socketEndpoint, name: 'Player ' + (index + 1), seats: pages.length });
  await command(pages[0], 'create', start(0));
  await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room);
  const room = await pages[0].evaluate(() => window.fortressOnline.room);
  await Promise.all(pages.slice(1).map((page, index) => command(page, 'join', { ...start(index + 1), room })));
  await all(page => wait(page, () => window.fortressOnline.ready_enabled));
  await all(page => command(page, 'ready'));
  await wait(pages[0], () => window.fortressOnline.start_enabled);
  const slots = await all(page => page.evaluate(() => window.fortressOnline.slot));
  if (receiver !== null) await pages[receiver].evaluate(donor => {
    // Hold the donor's first non-neutral input, before later frontiers fill the prediction window.
    window.fortressWideMesh.holdSlot = donor;
    window.fortressWideMesh.holdValue = 4;
  }, slots[donor]);
  await all((page, index) => page.keyboard.down(keys[index % keys.length]));
  await command(pages[0], 'start');
  await all(page => wait(page, count => window.fortressOnline.state === 'playing'
    && Object.keys(window.fortressWideMesh.direct).length === count - 1
    && window.fortressOnline.mesh_observation.relay_peers.length === 0, 30000, pages.length));
  if (receiver !== null) await wait(pages[receiver], donor => window.fortressWideMesh.missingFrame !== undefined
    && window.fortressOnline.confirmed < window.fortressWideMesh.missingFrame
    && window.fortressOnline.mesh_observation.predicted_inputs[donor] >= window.fortressWideMesh.missingFrame, 5000, slots[donor]);
  if (suspensionRole) await all(page => wait(page, () => window.fortressOnline.confirmed >= 16));
  const before = await observe();
  await refreshInputs(before);
  const finish = async () => {
    await all(page => command(page, 'pause_lobby'));
    const after = await observe();
    await all(page => command(page, 'leave'));
    await all(page => wait(page, () => window.fortressOnline.state === 'offline'
      && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)
      && window.fortressResources.channels.every(channel => channel.readyState === 'closed')
      && window.fortressResources.connections.every(connection => connection.connectionState === 'closed' && connection.iceConnectionState === 'closed')));
    const teardown = await all(page => page.evaluate(resourceCounts));
    return { passed: true, before, after, teardown };
  };
  // Value: a page that just played a relay room must start the next room with an empty relay capture.
  const reuseRoom = async () => {
    // finish() pauses the lobby so its last sample is stable; resume it for the next room.
    await all(page => command(page, 'resume_lobby'));
    // The first room's direct packets and channel ids describe that room only.
    await all(page => page.evaluate(() => {
      window.fortressWideMesh.direct = {};
      window.fortressWideMesh.channels = {};
    }));
    const start = index => ({ endpoint: socketEndpoint, name: 'Reuse ' + (index + 1), seats: pages.length });
    const observe = () => all(page => page.evaluate(() => ({
      state: window.fortressOnline.state,
      room: window.fortressOnline.room,
      room_id: window.fortressOnline.room_id,
      slot: window.fortressOnline.slot,
      confirmed: window.fortressOnline.confirmed,
      page_token: window.fortressWideMesh.pageToken,
      direct_channels: window.fortressWideMesh.channelIds(),
      mesh_observation: window.fortressOnline.mesh_observation,
    })));
    await command(pages[0], 'create', start(0));
    await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room);
    const room = await pages[0].evaluate(() => window.fortressOnline.room);
    await Promise.all(pages.slice(1).map((page, index) => command(page, 'join', { ...start(index + 1), room })));
    await all(page => wait(page, () => window.fortressOnline.ready_enabled && window.fortressOnline.room_id));
    // The capture belongs to the room, so the pre-start sample is the decisive baseline.
    const baseline = await observe();
    await all(page => command(page, 'ready'));
    await wait(pages[0], () => window.fortressOnline.start_enabled);
    await command(pages[0], 'start');
    await all((page, index) => wait(page, expected => window.fortressOnline.state === 'playing'
      && window.fortressOnline.confirmed >= 4
      && Object.keys(window.fortressWideMesh.direct).length === expected - 1
      && window.fortressOnline.mesh_observation.route === 'mesh'
      && window.fortressOnline.mesh_observation.generation
      && window.fortressOnline.mesh_observation.relay_peers.length === 0, 30000, pages.length));
    await all(page => command(page, 'pause_lobby'));
    const playing = await observe();
    await all(page => command(page, 'leave'));
    await all(page => wait(page, () => window.fortressOnline.state === 'offline'
      && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)
      && window.fortressResources.channels.every(channel => channel.readyState === 'closed')
      && window.fortressResources.connections.every(connection => connection.connectionState === 'closed' && connection.iceConnectionState === 'closed')));
    return { room, room_id: baseline[0].room_id, baseline, playing, teardown: await all(page => page.evaluate(resourceCounts)) };
  };
  if (suspensionRole) {
    const evidence = await observeMeshSuspension({ pages, before, wait, suspend, inputBoundary, silent: suspensionRole === 'suspended-silent' });
    return { ...await finish(), ...evidence };
  }
  if (receiver === null) {
    await all((page, index) => wait(page, expected => window.fortressOnline.confirmed >= expected, 30000,
      Math.max(inputBoundary + 1, before[index].confirmed + 12)));
    return finish();
  }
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
  }, { target: index === receiver || index === donor ? slots[1 - index] : -1, holdSignals: !silent }));
  const correction = await pages[receiver].evaluate(({ receiver, donorSlot, donorUuid, silence, verifyCarrier }) => {
    const probe = window.fortressWideMesh;
    const state = window.fortressOnline;
    const missing = probe.missingFrame;
    const predicted = state.mesh_observation.predicted_inputs[donorSlot];
    if (probe.original.readyState !== 'open' || !(state.confirmed < missing && missing <= predicted)) {
      throw new Error('selected peer must still be predicting when the direct fault starts');
    }
    if (verifyCarrier) {
      window.fortressRelayReconnect.repairFrame = missing;
      window.fortressRelayReconnect.repairSender = donorUuid.replaceAll('-', '');
      if (probe.exactRepair) window.fortressRelayReconnect.repairCarriers = [];
    }
    if (probe.recordLoad) {
      probe.repairArmed = true;
      window.fortressRelayReconnect.stampRepair = () => ({
        order: ++probe.repairOrder, restores: probe.restores, original_channel: probe.original.readyState,
      });
    }
    probe.recordFault?.(state.slot, donorSlot, silence ? 'silence' : 'close');
    if (silence) probe.silentChannel = probe.original;
    else probe.original.close();
    return { index: receiver, missing, predicted, wire: probe.missingWire, confirmed: state.confirmed, restores: probe.restores ?? state.restores };
  }, { receiver, donorSlot: slots[donor], donorUuid: before[donor].uuid, silence: silent, verifyCarrier: verifyRepairCarrier });
  await Promise.all([receiver, donor].map(index => {
    const page = pages[index];
    const requireCorrection = index === correction.index;
    const confirmed = Math.max(24, before[index].confirmed + 12, requireCorrection ? correction.predicted + 1 : 0);
    return wait(page, expected => {
      const state = window.fortressOnline;
      if (state.mesh_repair_acceptance?.accepted === false) throw new Error('first original relay repair has no matching private carrier');
      return window.fortressWideMesh.original.readyState === expected.channel
        && state.confirmed >= expected.confirmed
        && (!expected.requireCorrection || (state.restores > expected.restores
          && (!expected.verifyCarrier || window.fortressRelayReconnect.repairRelay)
          && (expected.channel === 'closed' || window.fortressRelayReconnect.laterRelay)))
        && window.fortressRelayReconnect.bySender[expected.uuid.replaceAll('-', '')]
        && state.mesh_observation.relay_peers.includes(expected.uuid);
    }, 30000,
    { uuid: before[1 - index].uuid, confirmed, restores: correction.restores, requireCorrection,
      verifyCarrier: pages.length === 2 || exactRepair, channel: silent ? 'open' : 'closed' });
  }));
  if (exactRepair) {
    await all(page => page.evaluate(() => {
      const probe = window.fortressWideMesh;
      probe.direct = {};
      probe.directFence = window.fortressOnline.confirmed;
    }));
    await all((page, index) => wait(page, peers => {
      const probe = window.fortressWideMesh;
      return window.fortressOnline.confirmed >= probe.directFence + 4 && peers.every(slot => slot in probe.direct);
    }, 30000, slots.filter((_, sender) => sender !== index && !(index < 2 && sender === 1 - index))));
  }
  await all(page => wait(page, () => window.fortressOnline.confirmed >= 24));
  const during = await observe();
  await refreshInputs(during);
  if (silent) await pages[receiver].evaluate(() => window.fortressWideMesh.original.close());
  await all(page => page.evaluate(() => {
    window.fortressWideMesh.direct = {};
    window.fortressWideMesh.releaseSignals();
  }));
  await all((page, index) => wait(page, expected => window.fortressOnline.confirmed >= expected.confirmed
    && Object.keys(window.fortressWideMesh.direct).length === expected.count - 1
    && (!expected.replacement || (window.fortressWideMesh.channels[window.fortressWideMesh.targetSlot]?.readyState === 'open'
      && window.fortressWideMesh.channels[window.fortressWideMesh.targetSlot] !== window.fortressWideMesh.original))
    && window.fortressOnline.mesh_observation.relay_peers.length === 0,
    pages.length > 4 ? WIDE_MESH_RECOVERY.release_wait_ms : WIDE_MESH_RECOVERY.four_seat_wait_ms,
  { replacement: exactRepair && (index === receiver || index === donor), count: pages.length, confirmed: Math.max(inputBoundary + 1, during[index].confirmed + 12) }));
  const result = { ...await finish(), correction, during };
  if (silent) result.reuse = await reuseRoom();
  return result;
}

module.exports = {
  instrumentWideMesh,
  runWideMesh: options => boundedRoom(() => runWideMesh(options), WIDE_MESH_RECOVERY.room_timeout_ms, 'online wide mesh'),
  runWideMeshForTest: runWideMesh,
  WIDE_MESH_RECOVERY,
};
