const { boundedRoom } = require('./webrtc_watchdog.cjs');

function instrumentReplans() {
  const Socket = window.WebSocket;
  const hex = bytes => Array.from(bytes, value => value.toString(16).padStart(2, '0')).join('');
  const probe = { plan: null, socket: null, signals: [], held: true, direct: '', armed: false, late: null };
  window.fortressReplans = probe;
  const inject = value => probe.socket.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(value) }));
  probe.relay = generation => inject({ ...probe.plan, data: { ...probe.plan.data,
    generation, topology: 'relay', transport: 'relay', peers: [], ice_servers: [] } });
  probe.mesh = () => inject(probe.plan);
  probe.releaseSignals = () => {
    probe.held = false;
    for (const signal of probe.signals.splice(0)) probe.socket.send(signal);
  };
  window.WebSocket = new Proxy(Socket, {
    construct(target, args, type) {
      const socket = Reflect.construct(target, args, type);
      const send = socket.send.bind(socket);
      socket.send = data => {
        if (probe.held && typeof data === 'string' && JSON.parse(data).type === 'Signal') {
          if (probe.signals.length === 32) throw new Error('replan signaling hold exhausted');
          probe.signals.push(data);
        } else send(data);
      };
      socket.addEventListener('message', event => {
        if (probe.plan || !event.isTrusted || typeof event.data !== 'string') return;
        const plan = JSON.parse(event.data);
        if (plan.type !== 'SessionPlan') return;
        if (plan.data.topology !== 'mesh' || plan.data.transport !== 'webrtc' || plan.data.peers.length !== 1) {
          throw new Error('replan fixture requires the pinned server mesh plan');
        }
        probe.plan = plan;
        probe.socket = socket;
        event.stopImmediatePropagation();
        probe.relay('041378e1-f2a7-4ac4-b019-2a28cda86480');
      });
      return socket;
    },
  });
  probe.observeHandler = (channel, receiver) => {
    channel.addEventListener('message', event => {
      if (!event.isTrusted || !(event.data instanceof ArrayBuffer)) return;
      const bytes = new Uint8Array(event.data);
      if (bytes.length < 54 || bytes.length > 1200 || bytes[6] !== 3 || bytes[7] !== 0) return;
      if (!probe.direct) probe.direct = hex(bytes);
      if (!probe.armed) return;
      event.stopImmediatePropagation();
      if (probe.late) return;
      const owned = bytes.slice();
      const handler = receiver.capture();
      if (!handler) throw new Error('retired input has no live Godot receiver');
      probe.late = { wire: hex(owned), queued: null, after: null, fenced: false };
      probe.queueLate = () => { probe.late.queued = receiver.replay(owned); };
      probe.replayRetired = () => {
        probe.late.fenced = channel.readyState === 'closed' && channel.onmessage === null;
        probe.late.after = receiver.replay(owned);
      };
    });
  };
}

async function runOnlineReplans({ pages, socketEndpoint, command, wait, resourceCounts }) {
  const onAll = action => Promise.all(pages.map(action));
  const observe = () => onAll(page => page.evaluate(() => ({ ...window.fortressOnline,
    resources: { channels: window.fortressResources.channels.length, connections: window.fortressResources.connections.length,
      closed: window.fortressResources.channels.filter(channel => channel.readyState === 'closed').length,
      socket_open: window.fortressReplans.socket?.readyState === WebSocket.OPEN },
    relay_wire: window.fortressRelayReconnect.captured?.carrier, direct_wire: window.fortressReplans.direct,
    signals_held: window.fortressReplans.held, late: window.fortressReplans.late,
    server_generation: window.fortressReplans.plan.data.generation,
  })));
  const confirm = (frame, route) => onAll(page => wait(page, expected => window.fortressOnline.state === 'playing'
    && window.fortressOnline.replan.route === expected.route && window.fortressOnline.confirmed >= expected.frame, 30000, { frame, route }));
  await command(pages[0], 'create', { endpoint: socketEndpoint, name: 'Creator' });
  await wait(pages[0], () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room !== '');
  const room = await pages[0].evaluate(() => window.fortressOnline.room);
  await command(pages[1], 'join', { endpoint: socketEndpoint, name: 'Joiner', room });
  await onAll(page => wait(page, () => window.fortressOnline.ready_enabled));
  await onAll(page => command(page, 'ready'));
  await wait(pages[0], () => window.fortressOnline.start_enabled);
  await onAll((page, index) => page.keyboard.down(index === 0 ? 'KeyD' : 'KeyW'));
  await onAll(page => page.evaluate(() => { window.fortressRelayReconnect.hold = true; }));
  await command(pages[0], 'start');
  await onAll(page => wait(page, () => window.fortressOnline.predicted_frame >= 2
    && window.fortressRelayReconnect.coversFrame(window.fortressOnline.predicted_frame, 1)));
  await onAll(page => page.evaluate(() => {
    const gate = window.fortressRelayReconnect;
    gate.hold = false;
    for (const row of gate.held.splice(0)) gate.deliver(row.socket, row.carrier);
  }));
  await confirm(24, 'relay');
  const initial = await observe();
  await onAll(page => page.evaluate(() => window.fortressReplans.mesh()));
  await confirm(Math.max(...initial.map(peer => peer.confirmed)) + 12, 'mesh');
  await onAll(page => page.evaluate(() => { window.fortressRelayReconnect.captured = null; }));
  await onAll(page => wait(page, () => !!window.fortressRelayReconnect.captured));
  const warmup = await observe();
  await onAll(page => page.evaluate(() => window.fortressReplans.releaseSignals()));
  await confirm(100, 'mesh');
  await onAll(page => wait(page, () => !!window.fortressReplans.direct));
  const mesh = await observe();
  await onAll(page => page.evaluate(() => { window.fortressReplans.armed = true; }));
  await onAll(page => wait(page, () => !!window.fortressReplans.late));
  await onAll(page => command(page, 'pause_lobby'));
  const retirement = await observe();
  await onAll(page => page.evaluate(() => {
    window.fortressReplans.queueLate();
    window.fortressReplans.relay('66baff5b-16fa-456e-9c5e-1cdbf8773bad');
  }));
  await onAll(page => command(page, 'resume_lobby'));
  await confirm(Math.max(...retirement.map(peer => peer.confirmed)) + 16, 'relay');
  await onAll(page => page.evaluate(() => window.fortressReplans.replayRetired()));
  await onAll(page => page.evaluate(() => { window.fortressRelayReconnect.captured = null; }));
  await onAll(page => wait(page, () => !!window.fortressRelayReconnect.captured));
  await onAll(page => command(page, 'pause_lobby'));
  const final = await observe();
  await onAll((page, index) => page.keyboard.up(index === 0 ? 'KeyD' : 'KeyW'));
  await onAll(page => command(page, 'leave'));
  await onAll(page => wait(page, () => window.fortressOnline.state === 'offline'
    && window.fortressResources.websockets.every(socket => socket.readyState === WebSocket.CLOSED)));
  const teardown = await onAll(page => page.evaluate(resourceCounts));
  return { initial, warmup, mesh, retirement, final, teardown };
}

module.exports = { instrumentReplans, runOnlineReplans: options => boundedRoom(() => runOnlineReplans(options), 120000, 'online replans') };
