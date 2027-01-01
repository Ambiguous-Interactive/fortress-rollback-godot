const { boundedRoom } = require('./webrtc_watchdog.cjs');

// Mirror online_bridge.gd snapshot retention: dense below 256, then every 16 frames.
function repairCheckpoint(frame) {
  const next = Math.max(frame + 1, 0);
  return next < 256 ? next : Math.ceil(next / 16) * 16;
}

function instrumentTurnMesh(configuration, mode, decodeRelayDelivery) {
  const resources = window.fortressResources;
  const probe = { peers: new Map(), latest: {}, watchDisabled: mode === 'watch-disabled', repair: null, released: null };
  window.fortressTurnMesh = probe;
  const now = () => Math.floor(performance.now() * 1000);
  const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
  const inputRange = bytes => {
    if (bytes.length < 90 || bytes[6] !== 3 || bytes[7] !== 0 || bytes[54] !== 1 || bytes[56] !== 4) return null;
    const view = new DataView(bytes.buffer, bytes.byteOffset);
    const first = view.getInt32(44, true);
    const count = view.getUint16(52, true);
    return bytes.length === 89 + count ? { first, end: first + count, slot: bytes[55] } : null;
  };

  probe.configurePeer = uuid => {
    const connection = resources.connections.at(-1);
    if (!connection || connection.signalingState !== 'stable' || [...probe.peers.values()].some(peer => peer.connection === connection))
      throw new Error('SDK peer does not own a new browser connection');
    if (uuid === probe.target) {
      connection.setConfiguration({ ...connection.getConfiguration(), iceTransportPolicy: 'relay', iceServers: [configuration] });
    }
    probe.peers.set(uuid, { connection, channels: [] });
  };

  const create = RTCPeerConnection.prototype.createDataChannel;
  RTCPeerConnection.prototype.createDataChannel = function(label, options) {
    const channel = create.call(this, label, options);
    const peer = [...probe.peers.values()].find(entry => entry.connection === this);
    if (!peer) throw new Error('unbound gameplay channel');
    peer.channels.push(channel);
    if (channel.id !== 3) return channel;
    channel.addEventListener('message', event => {
      if (!event.isTrusted || !(event.data instanceof ArrayBuffer)) return;
      const bytes = new Uint8Array(event.data);
      const range = inputRange(bytes);
      if (!range) return;
      const wire = hex(bytes);
      if (peer.connection === probe.peers.get(probe.target)?.connection) {
        if (probe.holding && probe.holdSlot === range.slot) {
          const changed = bytes.subarray(89).indexOf(4);
          if (changed >= 0) {
            probe.repair ??= { frame: range.first + changed, wire, held_us: now(), held: 0 };
            probe.repair.held++;
            event.stopImmediatePropagation();
            return;
          }
        }
        if (probe.released !== null && probe.repair && range.first <= probe.repair.frame && probe.repair.frame < range.end)
          probe.directRepair ??= { wire, us: now() };
      }
      probe.latest[range.slot] = { wire, us: now() };
    });
    return channel;
  };

  const Socket = window.WebSocket;
  window.WebSocket = new Proxy(Socket, {
    construct(target, args, type) {
      const socket = Reflect.construct(target, args, type);
      socket.addEventListener('message', event => {
        if (!event.isTrusted || !(event.data instanceof ArrayBuffer) || !probe.repair) return;
        const raw = new Uint8Array(event.data);
        if (raw[0] !== 1 || raw.length > 2048) return;
        const delivery = decodeRelayDelivery(raw);
        const envelope = delivery?.envelope;
        if (!envelope || delivery.from !== probe.target.replaceAll('-', '')) return;
        const room = window.fortressOnline;
        if (hex(envelope.subarray(0, 53)) !== '4653523101' + room.session_id + delivery.from + room.uuid.replaceAll('-', '')) return;
        const range = inputRange(envelope.subarray(57));
        if (range && range.first <= probe.repair.frame && probe.repair.frame < range.end)
          probe.repairRelay ??= { carrier: hex(raw), us: now() };
      });
      return socket;
    },
  });

  const state = ({ connection, channels }) => ({
    connection: connection.connectionState, ice: connection.iceConnectionState, transport_ice: connection.sctp?.transport?.iceTransport?.state,
    channels: channels.map(channel => [channel.id, channel.readyState]),
  });
  probe.socketStates = () => resources.websockets.map(socket => socket.readyState);
  probe.states = () => Object.fromEntries([...probe.peers].map(([uuid, peer]) => [uuid, state(peer)]));
  probe.routes = () => Promise.all([...probe.peers].map(async ([uuid, peer]) => {
    const stats = await peer.connection.getStats();
    const rows = [...stats.values()].filter(row => row.type === 'transport' && row.selectedCandidatePairId);
    if (rows.length !== 1) throw new Error('selected ICE pair missing for ' + uuid);
    const pair = stats.get(rows[0].selectedCandidatePairId);
    const candidate = id => {
      const { address, port, candidateType, protocol, relayProtocol, url, usernameFragment } = stats.get(id);
      return { address, port, candidateType, protocol, relayProtocol, url, usernameFragment };
    };
    return [uuid, { id: pair.id, state: pair.state, nominated: pair.nominated, sent: pair.bytesSent, received: pair.bytesReceived,
      local: candidate(pair.localCandidateId), remote: candidate(pair.remoteCandidateId), ...state(peer) }];
  })).then(Object.fromEntries);
  probe.terminal = () => {
    const { room, room_id, session_id, uuid, game_lifetime, slot, epoch_us, mesh_observation } = window.fortressOnline;
    probe.failure ??= { us: now(), peers: probe.states(), sockets: probe.socketStates(),
      identity: { room, room_id, session_id, uuid, game_lifetime, slot, epoch_us, mesh_observation } };
  };
  probe.release = () => {
    probe.latest = {};
    probe.released = now();
    probe.holding = false;
    return { us: probe.released, peers: probe.states(), sockets: probe.socketStates() };
  };
}

async function runTurnMesh({ pages, socketEndpoint, command, wait, resourceCounts, mode, turn }) {
  pages = [...pages];
  const all = callback => Promise.all(pages.map(callback));
  const observe = () => all(page => page.evaluate(() => {
    const probe = window.fortressTurnMesh;
    return { ...window.fortressOnline, direct: probe.latest, direct_repair: probe.directRepair, relay_repair: probe.repairRelay,
      browser_peers: probe.states(), sockets: probe.socketStates(), terminal_browser: probe.failure };
  }));
  const refreshInputs = async samples => {
    const histories = await all((page, index) => {
      const sample = samples[index];
      if (sample.state !== 'playing') return null;
      return page.evaluate(function turnPhaseInputs(expected) {
        const state = window.fortressOnline;
        if (!state || state.state !== 'playing' || state.room !== expected.room || state.room_id !== expected.room_id
            || state.game_lifetime !== expected.game_lifetime || state.session_id !== expected.session_id) return null;
        return state.inputs;
      }, { room: sample.room, room_id: sample.room_id, game_lifetime: sample.game_lifetime, session_id: sample.session_id });
    });
    for (const [index, sample] of samples.entries()) {
      const inputs = histories[index];
      if (inputs === null) continue;
      if (!Array.isArray(inputs) || !Number.isInteger(sample.confirmed) || inputs.length <= sample.confirmed)
        throw new Error('TURN input history did not cover the phase sample');
      sample.inputs = inputs;
    }
  };
  const options = index => ({ endpoint: socketEndpoint, name: 'Player ' + (index + 1), seats: pages.length });
  await all(page => wait(page, () => window.fortressOnline?.state === 'offline' && window.fortressOnline.received_frames?.length === 0));
  await command(pages[0], 'create', options(0));
  await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room);
  const room = await pages[0].evaluate(() => window.fortressOnline.room);
  await Promise.all(pages.slice(1).map((page, index) => command(page, 'join', { ...options(index + 1), room })));
  await all(page => wait(page, () => window.fortressOnline.ready_enabled));
  await all(page => command(page, 'ready'));
  const players = await all(page => page.evaluate(() => ({ uuid: window.fortressOnline.uuid, slot: window.fortressOnline.slot })));
  await all((page, index) => page.evaluate(uuid => { window.fortressTurnMesh.target = uuid; }, index < 2 ? players[1 - index].uuid : ''));
  await wait(pages[0], () => window.fortressOnline.start_enabled);
  await all((page, index) => index < 2 ? null : page.keyboard.down(['', '', 'KeyA', 'KeyS'][index]));
  await command(pages[0], 'start');
  await all(page => wait(page, () => window.fortressOnline.state === 'playing' && window.fortressOnline.confirmed >= 8
    && Object.keys(window.fortressTurnMesh.latest).length === 3, 30000));
  const before = await observe();
  await refreshInputs(before);
  // Choose a direction with room to predict before the fixture's bounded history fills.
  const prepareDeadline = performance.now() + 10000;
  while (true) {
    const seats = await Promise.all(pages.slice(0, 2).map(page => page.evaluate(() => {
      const { confirmed, frame } = window.fortressOnline;
      return { confirmed, frame };
    })));
    if (seats.some(seat => seat.frame >= 200) || performance.now() >= prepareDeadline)
      throw new Error('TURN pair did not enter a predictive input boundary within the capture window');
    const receiver = seats[0].frame === seats[1].frame
      ? seats.findIndex(({ confirmed, frame }) => frame <= confirmed + 5)
      : Number(seats[1].frame > seats[0].frame);
    if (receiver >= 0) {
      if (receiver === 1) {
        [pages[0], pages[1]] = [pages[1], pages[0]];
        [players[0], players[1]] = [players[1], players[0]];
        [before[0], before[1]] = [before[1], before[0]];
      }
      break;
    }
    await new Promise(resolve => setTimeout(resolve, 25));
  }
  await pages[0].evaluate(slot => {
    window.fortressTurnMesh.holdSlot = slot;
    window.fortressTurnMesh.holding = true;
  }, players[1].slot);
  await pages[1].keyboard.down('KeyW');
  await wait(pages[0], slot => {
    const repair = window.fortressTurnMesh.repair;
    const game = window.fortressOnline;
    return repair && game.repair_boundary && game.confirmed < repair.frame && game.received_frames[slot] < repair.frame
      && game.mesh_observation.predicted_inputs[slot] >= repair.frame;
  }, 5000, players[1].slot);
  const routes = await all(async page => {
    await wait(page, async () => {
      const probe = window.fortressTurnMesh;
      const sample = await probe.routes();
      if (Object.keys(sample).length !== 3 || Object.values(sample).some(route => route.state !== 'succeeded')) return false;
      probe.selectedRoutes = sample;
      return true;
    }, 500);
    return page.evaluate(() => window.fortressTurnMesh.selectedRoutes);
  });
  for (const [index, player] of players.entries()) {
    if (Object.keys(routes[index]).length !== 3) throw new Error('incomplete ICE pair inventory');
    for (const [otherIndex, other] of players.entries()) {
      if (index === otherIndex) continue;
      const route = routes[index][other.uuid];
      const reciprocal = routes[otherIndex][player.uuid]?.local;
      const selected = index < 2 && otherIndex < 2;
      if (!route || !reciprocal || route.connection !== 'connected' || !route.nominated || route.state !== 'succeeded'
          || route.sent <= 0 || route.received <= 0 || route.local.protocol !== 'udp' || route.remote.protocol !== 'udp'
          || (selected && (route.local.url !== turn.url || route.local.relayProtocol !== 'udp' || route.local.address !== turn.address
            || route.remote.address !== reciprocal.address || route.remote.port !== reciprocal.port
            || route.remote.usernameFragment !== reciprocal.usernameFragment || route.local.port === route.remote.port))
          || [route.local, route.remote].some(candidate => (candidate.candidateType === 'relay') !== selected))
        throw new Error('unexpected selected gameplay route ' + JSON.stringify({ index, otherIndex, route }));
    }
  }
  const pending = await pages[0].evaluate(slot => {
    const { repair, repairRelay } = window.fortressTurnMesh;
    const game = window.fortressOnline;
    if (!(game.confirmed < repair.frame && game.received_frames[slot] < repair.frame && !repairRelay && game.state === 'playing'))
      throw new Error('prediction was no longer pending before the TURN action');
    return { ...repair, predicted: game.mesh_observation.predicted_inputs[slot], boundary: game.repair_boundary,
      restores: game.restores, confirmed: game.confirmed, received: game.received_frames[slot], us: Math.floor(performance.now() * 1000) };
  }, players[1].slot);
  const frontiers = await all(page => page.evaluate(() => {
    const game = window.fortressOnline;
    if (game.state !== 'playing' || game.mesh_observation.relay_peers_seen.length || window.fortressTurnMesh.socketStates()[0] !== 1)
      throw new Error('gameplay switched routes before the TURN action');
    return game.frame;
  }));
  turn.assertLive();
  const turnExit = mode === 'healthy' ? null : await turn.stop();
  const release = await all(page => page.evaluate(() => window.fortressTurnMesh.release()));
  const advanced = mode !== 'watch-disabled';
  if (advanced) {
    const frontier = Math.max(...frontiers, pending.predicted) + 12;
    const checkpoint = repairCheckpoint(pending.frame);
    await all(page => wait(page, target => {
      const state = window.fortressOnline;
      return state.state === 'failed' || (state.confirmed >= target.frontier && state.frame >= target.frontier
        && state.snapshot_ceiling >= target.checkpoint);
    }, 30000, { frontier, checkpoint }));
  } else {
    await wait(pages[0], () => window.fortressOnline.state === 'failed' || window.fortressOnline.confirmed >= window.fortressTurnMesh.repair.frame, 10000);
  }
  const after = await observe();
  await refreshInputs(after);
  await all(page => command(page, 'leave'));
  await all(page => wait(page, () => window.fortressOnline.state === 'offline'
    && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)
    && window.fortressResources.channels.every(channel => channel.readyState === 'closed')
    && window.fortressResources.connections.every(connection => connection.connectionState === 'closed' && connection.iceConnectionState === 'closed')));
  const teardown = await all(page => page.evaluate(resourceCounts));
  return { passed: true, mode, routes, before, pending, frontiers, turn: { url: turn.url, address: turn.address, exit: turnExit }, release, after, teardown };
}

module.exports = { instrumentTurnMesh, runTurnMesh: options => boundedRoom(() => runTurnMesh(options), 120000, 'online TURN mesh') };
