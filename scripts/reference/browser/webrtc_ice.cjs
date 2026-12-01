// Drive one local TURN route through three independent exported two-peer rooms.
const { spawn } = require('node:child_process');
const { randomBytes } = require('node:crypto');
const { createSocket } = require('node:dgram');
const { createServer } = require('node:net');
const fs = require('node:fs');
const path = require('node:path');
const { boundedRoom } = require('./webrtc_watchdog.cjs');

async function startTurn(root, diagnostic) {
  const address = process.env.FORTRESS_ICE_ADDRESS;
  const executable = process.env.FORTRESS_ICE_TURN;
  const protocol = process.env.FORTRESS_ICE_TURN_PROTOCOL;
  if (!address || !executable || !diagnostic || !['udp', 'tcp'].includes(protocol)) throw new Error('invalid TURN fixture arguments');
  const probe = protocol === 'tcp' ? createServer() : createSocket('udp4');
  await new Promise((resolve, reject) => {
    probe.once('error', reject);
    if (protocol === 'tcp') probe.listen(0, address, resolve);
    else probe.bind(0, address, resolve);
  });
  const port = probe.address().port;
  await new Promise(resolve => probe.close(resolve));
  const url = `turn:${address}:${port}?transport=${protocol}`;
  const password = randomBytes(16).toString('hex');
  const args = ['-n', '--no-cli', protocol === 'tcp' ? '--no-udp' : '--no-tcp', '--no-tls', '--no-dtls', '--lt-cred-mech', '--realm=fortress.local',
    `--user=fixture:${password}`, `--listening-ip=${address}`, `--relay-ip=${address}`, '--relay-threads=1',
    `--listening-port=${port}`, `--allowed-peer-ip=${address}`, '--denied-peer-ip=0.0.0.0-255.255.255.255',
    '--no-multicast-peers', `--pidfile=${path.join(root, 'turn.pid')}`, `--userdb=${path.join(root, 'turn.sqlite')}`, '--log-file=stdout', '--simple-log'];
  const log = fs.openSync(diagnostic + '.turn', 'w', 0o600);
  let child;
  try { child = spawn(executable, args, { stdio: ['ignore', log, log] }); }
  finally { fs.closeSync(log); }
  let exit = null;
  const closed = new Promise(resolve => {
    child.once('error', error => { exit = { error: error.message }; resolve(exit); });
    child.once('exit', (code, signal) => { exit = { code, signal }; resolve(exit); });
  });
  let killed = false;
  return { url, address, protocol, configuration: { urls: url, username: 'fixture', credential: password },
    assertLive() { if (exit || !child.pid) throw new Error('owned TURN fixture exited: ' + JSON.stringify(exit)); },
    async stop() {
      if (!killed && !exit) {
        killed = child.kill('SIGKILL');
        if (!killed) throw new Error('unable to stop owned TURN fixture');
      }
      const result = await boundedRoom(() => closed, 5000, 'TURN process exit');
      if (!killed || result.code !== null || result.signal !== 'SIGKILL') throw new Error('unexpected TURN process exit');
      return result;
    } };
}

function instrumentIce({ mode, configuration }) {
  window.fortressIceMode = mode;
  const evidence = { events: [], channels: [], marks: {}, overflow: false };
  window.fortressRtc.ice = evidence;
  const now = () => Math.floor(performance.now() * 1000);
  const sockets = () => window.fortressSockets.map(record => record.socket.readyState);
  const peers = window.fortressResources;
  const connectionState = connection => ({ ice: connection.iceConnectionState, connection: connection.connectionState,
    transportIce: connection.sctp?.transport?.iceTransport?.state });
  const event = (kind, connection, detail) => {
    if (evidence.events.length >= 32) { evidence.overflow = true; return; }
    evidence.events.push({ kind, connection_index: peers.connections.indexOf(connection), us: now(),
      ...connectionState(connection), sockets: sockets(), channels: channelStates(), ...detail });
  };
  const NativeConnection = window.RTCPeerConnection;
  window.RTCPeerConnection = new Proxy(NativeConnection, { construct(target, args, newTarget) {
    const connection = Reflect.construct(target, [{ ...args[0], iceTransportPolicy: 'relay', iceServers: [configuration] }], newTarget);
    connection.addEventListener('iceconnectionstatechange', observation => event('ice', connection, { trusted: observation.isTrusted }));
    connection.addEventListener('connectionstatechange', observation => event('connection', connection, { trusted: observation.isTrusted }));
    return connection;
  } });
  const create = RTCPeerConnection.prototype.createDataChannel;
  RTCPeerConnection.prototype.createDataChannel = function(...args) {
    const channel = create.apply(this, args);
    evidence.channels.push({ id: channel.id, connection_index: peers.connections.indexOf(this) });
    channel.addEventListener('open', observation => event('channel', this, { id: channel.id, state: channel.readyState, trusted: observation.isTrusted }));
    channel.addEventListener('close', observation => event('channel', this, { id: channel.id, state: channel.readyState, trusted: observation.isTrusted }));
    return channel;
  };
  const channelStates = () => peers.channels.map(channel => ({ id: channel.id, state: channel.readyState }));
  window.fortressIceRecord = (kind, row) => {
    if (Object.hasOwn(evidence.marks, kind)) { evidence.overflow = true; return; }
    const index = evidence.channels.find(channel => channel.id === 3)?.connection_index;
    evidence.marks[kind] = { row, us: now(), sockets: sockets(), channels: channelStates(), ...connectionState(peers.connections[index]) };
  };
  window.fortressIceRoute = async () => {
    const indices = [...new Set(evidence.channels.map(channel => channel.connection_index))];
    if (indices.length !== 1) throw new Error('expected a single connection with gameplay channels');
    const [index] = indices;
    const connection = peers.connections[index];
    const iceTransport = connection.sctp.transport.iceTransport;
    iceTransport.addEventListener('statechange', observation => event('transport', connection, { trusted: observation.isTrusted }));
    const stats = await connection.getStats();
    const transports = [...stats.values()].filter(row => row.type === 'transport' && row.selectedCandidatePairId);
    if (transports.length !== 1) throw new Error('selected ICE pair missing');
    const pair = stats.get(transports[0].selectedCandidatePairId);
    const candidate = id => {
      const { address, port, candidateType, protocol, relayProtocol, url, usernameFragment } = stats.get(id);
      return { address, port, candidateType, protocol, relayProtocol, url, usernameFragment };
    };
    return { us: now(), index, id: pair.id, state: pair.state, nominated: pair.nominated,
      sent: pair.bytesSent, received: pair.bytesReceived, local: candidate(pair.localCandidateId), remote: candidate(pair.remoteCandidateId),
      ...connectionState(connection), sockets: sockets(), channels: channelStates() };
  };
  window.fortressIceAction = pair => {
    const pending = evidence.marks.IcePending;
    if (!pending || now() - pending.us >= 1000000 || document.body.dataset.fortressWebrtc !== undefined)
      throw new Error('pending correction action deadline');
    window.fortressIceRecord('action', { pair });
  };
  window.fortressIceCloseChannel = () => {
    const unreliable = peers.channels.filter(channel => channel.id === 3 && channel.readyState === 'open');
    if (unreliable.length !== 1) throw new Error('unreliable channel unavailable for control');
    unreliable[0].close();
    window.fortressIceRecord('channelClose', {});
  };
}

async function interruptIce(pages, turn, mode) {
  const mark = name => Promise.all(pages.map(async (page, index) => {
    const handle = await page.waitForFunction(name => {
      if (window.fortressRtc.ice.marks[name]) return { reached: true };
      const result = document.body.dataset.fortressWebrtc;
      return result === undefined ? false : { result };
    }, name, { timeout: 10000 });
    try {
      const observation = await handle.jsonValue();
      if (!observation.reached) throw new Error(`ICE page ${index} ended before ${name}: ${observation.result}`);
    } finally {
      await handle.dispose();
    }
  }));
  await mark('IcePredicted');
  await Promise.all(pages.map(page => page.evaluate(() => { window.fortressIceDeliver = true; })));
  await mark('IcePending');
  const routes = await Promise.all(pages.map(page => page.evaluate(() => window.fortressIceRoute())));
  const ordered = rows => JSON.stringify(rows.map(({ id, state }) => [id, state]));
  routes.forEach(({ local, remote, ice, connection, nominated, state, sent, received, sockets, channels }, index) => {
    const other = routes[1 - index].local;
    if (local.url !== turn.url || local.relayProtocol !== turn.protocol
        || local.address !== turn.address || remote.address !== other.address || remote.port !== other.port
        || remote.usernameFragment !== other.usernameFragment || local.port === remote.port
        || ![local, remote].every(candidate => candidate.candidateType === 'relay' && candidate.protocol === 'udp')
        || !['connected', 'completed'].includes(ice) || connection !== 'connected' || !nominated || state !== 'succeeded' || sent <= 0 || received <= 0
        || JSON.stringify(sockets) !== '[1]' || ordered(channels) !== '[[1,"open"],[2,"open"],[3,"open"]]')
      throw new Error('gameplay did not select the owned TURN route: ' + JSON.stringify(routes));
  });
  turn.assertLive();
  await Promise.all(pages.map((page, index) => page.evaluate(pair => window.fortressIceAction(pair), routes[index].id)));
  if (mode === 'channel') await pages[0].evaluate(() => window.fortressIceCloseChannel());
  const turnExit = mode === 'cut' ? await turn.stop() : null;
  await Promise.all(pages.map(page => page.evaluate(() => {
    window.fortressIceRecord('release', {});
    window.fortressIceContinue = true;
  })));
  return { routes, turnExit };
}

module.exports = { startTurn, instrumentIce, interruptIce };
