const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { setTimeout: pause } = require('node:timers/promises');
const { traceProxyWrites } = require('./native_relay_proxy.cjs');
const { boundedRoom } = require('./webrtc_watchdog.cjs');

const SELECTED_PAGE = 3;
const SEATS = 4;
const FIRST_INPUT_FRAME = 18;
const SAMPLES = 16;
const MAX_HEALTHY_SAMPLES = 256;
const SAMPLE_INTERVAL_MS = 20;
const STREAM_HIGH_WATER_MARK = 1;

function readTcpQueues() {
  const records = new Map(readFileSync('/proc/net/tcp', 'utf8').trim().split('\n').slice(1).flatMap(line => {
    const [, local, remote, state, buffers] = line.trim().split(/\s+/);
    if (state !== '01' || !local.startsWith('0100007F:') || !remote.startsWith('0100007F:')) return [];
    const ports = [local, remote].map(address => parseInt(address.slice(-4), 16));
    const [send, receive] = buffers.split(':').map(hex => parseInt(hex, 16));
    return [[ports.join('/'), { send, receive }]];
  }));
  return (local, remote) => records.get(`${local}/${remote}`) ?? null;
}

function createPhysicalRelay(mode, socketAddress, relayProxy, reportFailure) {
  assert.ok(['healthy', 'held'].includes(mode) && process.platform === 'linux');
  const sockets = new Map();
  const samples = [];
  const sampling = new AbortController();
  let room;
  let uuids;
  let trigger;
  let start;
  let stop;
  let healthyTimer;
  let complete;
  let closed;
  const allClosed = new Promise(resolve => { closed = resolve; });
  const finished = new Promise(resolve => { complete = resolve; });

  function sample() {
    sampling.signal.throwIfAborted();
    const queues = readTcpQueues();
    if (samples.length === MAX_HEALTHY_SAMPLES) samples.shift();
    samples.push({ at_ms: performance.now(), sockets: [...sockets].map(([page, { link, upstream, forwarding }]) => ({
      page, proxyKernel: queues(link.local, link.upstream), serverKernel: queues(link.upstream, link.local),
      readable: upstream.readableLength, forwarding: forwarding.writableLength, paused: upstream.isPaused(),
    })) });
  }

  function inspect(event, envelope) {
    if (trigger || !uuids || event.room !== room || event.recipient !== uuids[SELECTED_PAGE]) return;
    const firstOffset = 93 + 7 * SEATS;
    if (envelope.length <= firstOffset + 16 || envelope.readUInt32LE(81) !== 2 || envelope.readBigUInt64LE(85) !== BigInt(SEATS)
      || envelope.readBigUInt64LE(firstOffset + 8) !== BigInt(envelope.length - firstOffset - 16)) return;
    // The four-zero delta nudge repeats an acknowledged row without advancing input.
    if (envelope.length === firstOffset + 17 && envelope[firstOffset + 16] === 17) return;
    const first = envelope.readInt32LE(firstOffset);
    if (first >= FIRST_INPUT_FRAME) trigger = { ...event, first, envelope: envelope.toString('hex') };
  }

  async function hold(events) {
    if (!trigger || start !== undefined || !events.some(event => event.ordinal === trigger.ordinal)) return;
    start = performance.now();
    if (mode === 'healthy') {
      sample();
      stop = start;
      complete();
      return;
    }
    for (let index = 0; index < SAMPLES; index++) {
      if (index > 0) await pause(SAMPLE_INTERVAL_MS, undefined, { signal: sampling.signal });
      sample();
    }
    stop = performance.now();
    complete();
  }

  function closeLink(link, boundary) {
    link[boundary] = true;
    if (sockets.size === SEATS && [...sockets.values()].every(({ link }) => link.upstream_closed && link.browser_closed)) closed();
  }

  function stopHealthySampling() {
    clearInterval(healthyTimer);
  }

  function stopSampling() {
    stopHealthySampling();
    sampling.abort();
    complete();
  }

  return {
    highWaterMark: STREAM_HIGH_WATER_MARK,
    bind(ready) {
      uuids = ready.map(peer => peer.uuid.replaceAll('-', ''));
      room = ready[0].session_id.replaceAll('-', '');
      assert.ok(uuids.length === SEATS && new Set(uuids).size === SEATS);
      if (mode === 'healthy') {
        sample();
        healthyTimer = setInterval(() => {
          try {
            sample();
          } catch (error) {
            stopHealthySampling();
            reportFailure(error);
          }
        }, SAMPLE_INTERVAL_MS);
      }
    },
    forward(upstream, socket, request) {
      try {
        const address = socketAddress(request, socket);
        const page = address.page_index;
        assert.ok(Number.isInteger(page) && page >= 0 && page < SEATS && !sockets.has(page));
        assert.equal(upstream.readableHighWaterMark, STREAM_HIGH_WATER_MARK);
        const selected = page === SELECTED_PAGE;
        const inlet = relayProxy.open(address, selected ? inspect : undefined);
        const forwarding = traceProxyWrites(upstream, socket, inlet, selected ? events => hold(events).catch(error => {
          if (!sampling.signal.aborted) {
            reportFailure(error);
            throw error;
          }
        }) : undefined, STREAM_HIGH_WATER_MARK);
        const link = { index: page, local: upstream.localPort, upstream: upstream.remotePort, upstream_closed: false, browser_closed: false };
        sockets.set(page, { link, upstream, forwarding });
        upstream.once('close', () => closeLink(link, 'upstream_closed'));
        socket.once('close', () => closeLink(link, 'browser_closed'));
      } catch (error) {
        reportFailure(error);
        upstream.destroy();
        socket.destroy();
      }
    },
    async verifyDrained() {
      await finished;
      stopHealthySampling();
      for (let index = 0; index < 3; index++) {
        if (index > 0) await pause(SAMPLE_INTERVAL_MS, undefined, { signal: sampling.signal });
        sample();
      }
      return { page: SELECTED_PAGE, sender: trigger.sender, payload: trigger.envelope.slice(114), first: trigger.first, held: mode === 'held' };
    },
    stopSampling,
    waitClosed: () => allClosed,
    snapshot() {
      return { mode, room, uuids, selectedIndex: SELECTED_PAGE, start, stop, samples: [...samples], trigger,
        connections: [...sockets.values()].map(({ link }) => ({ ...link })) };
    },
  };
}

function instrumentPhysicalRelay() {
  const events = [];
  let active = true;
  let overflow = false;
  const record = (stage, values) => {
    if (!active) return;
    if (events.length === 4096) { overflow = true; return; }
    events.push({ stage, at: performance.now(), values });
  };
  window.fortressPhysical = {
    enqueue: (...values) => record('enqueue', values),
    unexpectedBatch: (...values) => record('unexpected_batch', values),
    poll: (...values) => record('poll', values),
    caller: (...values) => record('caller', values),
    native: (...values) => record('native', values),
    load: (...values) => record('load', values),
    advance: (...values) => record('advance', values),
    observedOriginalRecovery({ sender, payload, first, held }) {
      const accepted = events.findIndex(({ stage, values }) => stage === 'native' && values[2] === 0
        && values[0].replaceAll('-', '') === sender && values[1] === payload);
      if (accepted < 0) return false;
      const load = held ? events.findIndex(({ stage, values }, index) => index > accepted && stage === 'load' && values[1]) : accepted;
      return load >= 0 && events.some(({ stage, values }, index) => index > load && stage === 'advance' && values[0] >= first);
    },
    finish() { active = false; return { events, overflow }; },
  };
}

async function collectPhysicalPages(pages, timeout) {
  return (await Promise.allSettled(pages.map((page, index) => boundedRoom(
    () => page.evaluate(() => window.fortressPhysical?.finish()), timeout, `peer ${index} physical relay diagnostics`))))
    .map(result => result.status === 'fulfilled' ? result.value ?? null : { error: String(result.reason) });
}

module.exports = { readTcpQueues, collectPhysicalPages, createPhysicalRelay, instrumentPhysicalRelay };
