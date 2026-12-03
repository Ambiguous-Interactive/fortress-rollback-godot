// Qualifies genuine server-issued plans on the original Godot gameplay sockets.
const { boundedRoom } = require('./webrtc_watchdog.cjs');

function instrumentPromotion() {
  const Socket = window.WebSocket;
  const probe = { incompatible: false, socket: null, floor: null, mesh: null,
    request: null, response: null, signaling: [], holdSignals: true, direct: '', directAfterFrame: null };
  window.fortressMeshPromotion = probe;
  window.WebSocket = new Proxy(Socket, {
    construct(target, args, type) {
      const socket = Reflect.construct(target, args, type);
      const send = socket.send.bind(socket);
      Object.assign(probe, { socket, floor: null, mesh: null, request: null, response: null, signaling: [], holdSignals: true, direct: '', directAfterFrame: null });
      socket.send = data => {
        if (typeof data !== 'string') return send(data);
        const envelope = JSON.parse(data);
        if (envelope.type === 'Authenticate' && probe.incompatible) {
          envelope.data.supported_topologies = ['relay'];
          envelope.data.supported_transports = ['relay'];
          return send(JSON.stringify(envelope));
        }
        if (envelope.type === 'RoomOperation' && envelope.data.operation.type === 'PromoteToMesh') probe.request = envelope.data.operation_id;
        if (envelope.type === 'Signal' && probe.holdSignals) {
          if (probe.signaling.length >= 32) throw new Error('promotion signaling hold exhausted');
          probe.signaling.push(data);
        } else send(data);
      };
      socket.addEventListener('message', event => {
        if (!event.isTrusted || typeof event.data !== 'string') return;
        const envelope = JSON.parse(event.data);
        if (envelope.type === 'SessionPlan') {
          if (envelope.data.topology === 'relay') probe.floor = envelope.data;
          if (envelope.data.topology === 'mesh') probe.mesh = envelope.data;
        }
        if (envelope.type === 'RoomOperationResult' && envelope.data.operation_id === probe.request) probe.response = envelope.data;
      });
      probe.releaseSignals = () => {
        probe.holdSignals = false;
        for (const signal of probe.signaling.splice(0)) send(signal);
      };
      return socket;
    },
  });
  probe.observeDirect = channel => channel.addEventListener('message', event => {
    if (probe.direct || probe.directAfterFrame === null || !event.isTrusted || !(event.data instanceof ArrayBuffer)) return;
    const bytes = new Uint8Array(event.data);
    if (bytes.length < 54 || bytes.length > 1200 || bytes[6] !== 3 || bytes[7] !== 0) return;
    const input = new DataView(event.data);
    if (input.getInt32(44, true) + input.getUint16(52, true) <= probe.directAfterFrame + 1) return;
    probe.direct = Array.from(bytes, value => value.toString(16).padStart(2, '0')).join('');
  });
}

async function temporarySeat(endpoint, room) {
  const socket = new WebSocket(endpoint);
  const send = (type, data) => socket.send(JSON.stringify(data === undefined ? { type } : { type, data }));
  let joined;
  const abort = AbortSignal.timeout(10000);
  const start = new Promise((resolve, reject) => {
    socket.addEventListener('open', () => send('Authenticate', { app_id: 'fortress-live-webrtc', protocol_version: 2 }), { once: true });
    socket.addEventListener('error', () => reject(new Error('temporary seat socket failed')));
    socket.addEventListener('close', () => reject(new Error('temporary seat closed before joining')));
    abort.addEventListener('abort', () => reject(new Error('temporary seat did not join before its deadline')), { once: true });
    socket.addEventListener('message', event => {
      if (typeof event.data !== 'string') return;
      const { type, data } = JSON.parse(event.data);
      if (type === 'Authenticated') {
        send('JoinRoom', { game_name: 'fortress-online-integer', player_name: 'Temporary relay seat', room_code: room, max_players: 2 });
      } else if (type === 'RoomJoined') {
        joined = data.player_id;
        send('PlayerReady');
        resolve();
      } else if (type === 'Error' || type === 'RoomJoinFailed' || type === 'AuthenticationError') {
        reject(new Error('temporary seat refused: ' + type));
      }
    });
  });
  try {
    await start;
  } catch (error) {
    socket.close();
    throw error;
  }
  return {
    get player() { return joined; },
    async close() {
      if (socket.readyState === WebSocket.CLOSED) return;
      const closed = new Promise(resolve => socket.addEventListener('close', resolve, { once: true }));
      socket.close();
      await closed;
    },
  };
}

async function runOnlinePromotion({ pages, endpoint, socketEndpoint, command, wait, resourceCounts }) {
  const all = action => Promise.all(pages.map(action));
  const confirm = (frame, route) => all(page => wait(page, target => window.fortressOnline.state === 'playing'
    && window.fortressOnline.replan.route === target.route && window.fortressOnline.confirmed >= target.frame, 30000, { frame, route }));
  const observe = () => all(page => page.evaluate(() => {
    const probe = window.fortressMeshPromotion;
    return { ...window.fortressOnline, floor: probe.floor, mesh: probe.mesh, request: probe.request, response: probe.response,
      signal_count: probe.signaling.length, signals_held: probe.holdSignals, direct_wire: probe.direct,
      relay_wire: window.fortressRelayReconnect.captured?.carrier,
      relay_block_after: window.fortressRelayReconnect.discardAfterFrame,
      socket_open: probe.socket?.readyState === WebSocket.OPEN,
      socket_index: window.fortressResources.websockets.indexOf(probe.socket),
      channels: window.fortressResources.channels.length,
    };
  }));
  const originalInputs = () => all(page => page.evaluate(() => {
    const { slot, inputs } = window.fortressOnline;
    return { slot, inputs };
  }));
  const requestPromotion = async outcome => {
    await command(pages[0], 'promote_to_mesh');
    const code = await pages[0].evaluate(() => window.fortressOnline.promotion.code);
    if (code !== 0) throw new Error('promote_to_mesh returned ' + code);
    await wait(pages[0], result => window.fortressOnline.promotion.result_type === result, 30000, outcome);
  };
  const key = (method) => all((page, index) => page.keyboard[method](index === 0 ? 'KeyD' : 'KeyW'));
  const playWithCorrection = async start => {
    await key('down');
    await all(page => page.evaluate(() => {
      Object.assign(window.fortressRelayReconnect, { hold: true, captured: null, captureAfterFrame: -1 });
    }));
    await start();
    await all(page => wait(page, () => !!window.fortressOnline.predicted_boundary
      && window.fortressRelayReconnect.coversFrame(window.fortressOnline.predicted_frame, 1)));
    await all(page => page.evaluate(() => {
      const gate = window.fortressRelayReconnect;
      gate.hold = false;
      for (const row of gate.held.splice(0)) gate.deliver(row.socket, row.carrier);
    }));
    await confirm(24, 'relay');
  };
  const leave = async () => {
    await key('up');
    await all(page => command(page, 'leave'));
    await all(page => wait(page, () => window.fortressOnline.state === 'offline'
      && window.fortressResources.channels.every(channel => channel.readyState === 'closed')
      && window.fortressResources.connections.every(peer => peer.connectionState === 'closed' && peer.iceConnectionState === 'closed')
      && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)));
    return all(page => page.evaluate(resourceCounts));
  };
  const create = async () => {
    await command(pages[0], 'create', { endpoint: socketEndpoint, name: 'Creator' });
    await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room !== '');
    return pages[0].evaluate(() => window.fortressOnline.room);
  };
  const join = (room, extra = {}) => command(pages[1], 'join', { endpoint: socketEndpoint, name: 'Joiner', room, ...extra });
  const captureFreshRelay = async (frontiers) => {
    await all((page, index) => page.evaluate(frame => {
      Object.assign(window.fortressRelayReconnect, { captured: null, captureAfterFrame: frame });
    }, frontiers[1 - index]));
    await all(page => wait(page, () => !!window.fortressRelayReconnect.captured));
  };

  await pages[1].evaluate(() => { window.fortressMeshPromotion.incompatible = true; });
  await join(await create());
  await all(page => wait(page, () => window.fortressOnline.ready_enabled));
  await all(page => command(page, 'ready'));
  await wait(pages[0], () => window.fortressOnline.start_enabled);
  await playWithCorrection(() => command(pages[0], 'start'));
  const beforeRefusal = await observe();
  await requestPromotion('OperationFailed');
  const refusal = await all(page => page.evaluate(() => {
    const { slot, confirmed, inputs } = window.fortressOnline;
    return { slot, confirmed, submitted: inputs.length - 1 };
  }));
  await confirm(Math.max(...refusal.map(peer => peer.confirmed)) + 20, 'relay');
  await captureFreshRelay(refusal.map(peer => peer.submitted));
  const refused = await observe();
  const refusedInputs = await originalInputs();
  const refusedTeardown = await leave();

  const room = await create();
  const seed = await temporarySeat(endpoint, room);
  try {
    await wait(pages[0], () => window.fortressOnline.ready_enabled);
    await command(pages[0], 'seed_ready');
    await wait(pages[0], () => window.fortressOnline.all_ready);
    await command(pages[0], 'seed_start');
    await wait(pages[0], () => !!window.fortressMeshPromotion.floor);
    if (!seed.player) throw new Error('temporary seat did not join');
  } finally {
    await seed.close();
  }
  await wait(pages[0], () => !window.fortressOnline.ready_enabled);
  await pages[1].evaluate(() => { window.fortressMeshPromotion.incompatible = false; });
  await command(pages[0], 'watch_finalized_roster');
  await playWithCorrection(() => join(room, { prepare_finalized: true }));
  const initial = await observe();
  await requestPromotion('SessionPromoted');
  await all(page => wait(page, () => Boolean(window.fortressOnline.mesh_boundary.generation)));
  const accepted = await observe();
  await confirm(Math.max(...accepted.map(peer => peer.mesh_boundary.confirmed)) + 12, 'mesh');
  await captureFreshRelay(accepted.map(peer => peer.mesh_boundary.submitted));
  const warming = await observe();
  const release = await all(page => page.evaluate(() => {
    const { slot, inputs } = window.fortressOnline;
    return { slot, submitted: inputs.length - 1 };
  }));
  const fences = await all((page, index) => page.evaluate(submitted => {
    const relay = window.fortressRelayReconnect;
    const admitted = relay.admittedThroughFrame;
    const frame = Math.max(submitted, admitted);
    window.fortressMeshPromotion.directAfterFrame = frame;
    relay.discardAfterFrame = frame;
    window.fortressMeshPromotion.releaseSignals();
    return { slot: window.fortressOnline.slot, admitted, frame };
  }, release[1 - index].submitted));
  await confirm(Math.max(...fences.map(peer => peer.frame)) + 36, 'mesh');
  await all(page => wait(page, () => !!window.fortressMeshPromotion.direct));
  const direct = await observe();
  const directInputs = await originalInputs();
  const teardown = await leave();
  return { passed: true, beforeRefusal, refusal, refused, refusedInputs, refusedTeardown, initial, warming, release, fences, direct, directInputs, teardown };
}

module.exports = { instrumentPromotion,
  runOnlinePromotion: options => boundedRoom(() => runOnlinePromotion(options), 120000, 'online server promotion') };
