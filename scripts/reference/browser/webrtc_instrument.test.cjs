// Value: constructor tracking charges orphan connections that never create a data channel.
const assert = require('node:assert/strict');
const test = require('node:test');
const { instrument, isDropCanonicalFailure, isRoomContinueFailure, isProcessMissingFailure, resourcesClosed, closeDepartingRtc,
  releaseRecordingTail } = require('./webrtc.cjs');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const { pauseElapsed, registerOnlineInit, collectDiagnostics, measured } = require('./online.cjs');
const { runAsymmetric } = require('./webrtc_asymmetric.cjs');
const { instrumentWideMesh, runWideMeshForTest, WIDE_MESH_RECOVERY } = require('./online_wide_mesh.cjs');
const { interruptIce } = require('./webrtc_ice.cjs');
const { capturePhysicalFailure, createPhysicalReceipt, runPhysical } = require('./webrtc_physical.cjs');

// Value: protects=one browser per engine and context-first cleanup; fails_when=a launch repeats or a context rejection strands a browser; seam=owned clients
test('wide mixed room releases shared browsers after partial startup', async t => {
  for (const [phase, seatCount] of [['context', 1], ['page', 6]]) await t.test(phase, async () => {
    const startupFailure = new Error('Firefox startup failed during ' + phase);
    const closeFailure = new Error('Context close failed');
    const owned = [];
    const closedContexts = [];
    const closedBrowsers = [];
    const serverClose = [];
    const engines = ['chromium', 'firefox'];
    const launched = [];
    const playwright = Object.fromEntries(engines.map(engine => [engine, { async launch() {
      launched.push(engine);
      return {
        version: () => engine,
        async newContext() {
          const index = owned.length;
          if (phase === 'context' && index === 1) throw startupFailure;
          owned.push(engine);
          return {
            async newPage() {
              if (index === 5) throw startupFailure;
              return { on() {}, async addInitScript() {}, async goto() {}, async waitForFunction() {}, async evaluate() {} };
            },
            async close() {
              await Promise.resolve();
              closedContexts.push(index);
              if (index === 0) throw closeFailure;
            },
          };
        },
        async close() {
          assert.equal(closedContexts.filter(index => owned[index] === engine).length, owned.filter(name => name === engine).length);
          closedBrowsers.push(engine);
        },
      };
    } }]));
    const server = {
      address: () => ({ port: 123 }),
      close(done) {
        serverClose.push(closedBrowsers.length);
        done();
      },
    };
    const mocks = { playwright, './online_host.cjs': { createHost: async () => ({ server }) },
      './webrtc_display.cjs': { placeFirefox: async (_page, index) => ({ x: 80 * index }) } };
    const client = { exports: {} };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'online.cjs'), 'utf8') + '\nmodule.exports.main = main;', {
      module: client, require: name => mocks[name] ?? require(name),
      process: { argv: ['node', 'probe', '/export', 'ws://127.0.0.1:1/v3/ws', 'mixed-browser', '/events', '8', '40', 'healthy'],
        env: { FORTRESS_PLAYWRIGHT_PACKAGE: 'playwright' } },
      console: { error() {} },
    });
    await assert.rejects(client.exports.main(), error => error.errors?.includes(startupFailure) && error.errors.includes(closeFailure));
    assert.deepEqual(owned, Array.from({ length: seatCount }, (_, index) => engines[index % engines.length]));
    assert.deepEqual(launched, engines);
    assert.deepEqual(closedContexts.toSorted((a, b) => a - b), Array.from({ length: seatCount }, (_, index) => index));
    assert.deepEqual(closedBrowsers.toSorted(), engines);
    assert.deepEqual(serverClose, [2]);
  });
});

// Value: protects=TURN receipt uses the owned Chromium; fails_when=receipt references a removed browser; seam=runner publication
test('TURN mesh publishes the launched Chromium version', async () => {
  const page = { on() {}, async addInitScript() {}, async goto() {}, async waitForFunction() {}, async evaluate() {} };
  const browser = {
    version: () => '156.0.8078.4',
    async newContext() {
      return { newPage: async () => page, newCDPSession: async () => ({ async send() {} }) };
    },
    async close() {},
  };
  const server = { address: () => ({ port: 123 }), close: done => done() };
  const output = [];
  const mocks = {
    playwright: { chromium: { launch: async () => browser } },
    'node:fs': { mkdtempSync: () => '/turn', rmSync() {} },
    './online_host.cjs': { createHost: async () => ({ server }) },
    './webrtc_ice.cjs': { startTurn: async () => ({ stop: async () => 0 }) },
    './online_turn_mesh.cjs': { instrumentTurnMesh: function instrumentTurnMesh() {}, runTurnMesh: async () => ({ passed: true }) },
  };
  const client = { exports: {} };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'online.cjs'), 'utf8') + '\nmodule.exports.main = main;', {
    module: client, require: name => mocks[name] ?? require(name),
    process: { argv: ['node', 'probe', '/export', 'ws://127.0.0.1:1/v3/ws', 'turn-mesh-healthy', '/events', '4'],
      env: { FORTRESS_PLAYWRIGHT_PACKAGE: 'playwright' } },
    console: { log: value => output.push(JSON.parse(value)), error() {} },
  });
  await client.exports.main();
  assert.deepEqual(output, [{ passed: true, listener_exit: 0, browser: browser.version(), timings: {}, errors: [] }]);
});

// Value: protects=exact relay carrier attribution; fails_when=identical inner wires alias distinct outer deliveries; seam=live page observer
test('wide mesh attributes retransmissions to the exact carrier taken from the SDK', () => {
  const wire = 'ef';
  const first = { carrier: '0123', envelope: '00'.repeat(57) + wire, epoch: 1, seq: '23', arrival: { order: 1 } };
  const retry = { ...first, carrier: '0124', seq: '24', arrival: { order: 2 } };
  const gate = { repairCarriers: [first, retry] };
  const sandbox = vm.createContext({ window: { fortressRelayReconnect: gate, WebSocket: class {} }, RTCPeerConnection: class {} });
  vm.runInContext(`(${instrumentWideMesh.toString()})(8, true, true)`, sandbox);
  const probe = sandbox.window.fortressWideMesh;
  probe.repairOrder = 2;
  assert.throws(() => probe.recordRelayRepair(wire, '04', '0125', true), /does not identify one private carrier/);
  assert.equal(gate.repairRelay, undefined);
  probe.recordRelayRepair(wire, '04', first.carrier, true);
  assert.equal(gate.repairRelay.carrier, first.carrier);
  assert.equal(gate.repairRelay.seq, '23');
  assert.equal(gate.repairRelay.accepted.order, 3);
  assert.equal(gate.repairRelay.accepted.was_absent, true);
});

// A finished page without the marker must stop the controller before it releases inputs.
test('ICE intervention preserves a premature page result', async () => {
  const failure = '{"failure":"gameplay_failed"}';
  const page = {
    async waitForFunction(predicate, name) {
      const value = vm.runInNewContext(`(${predicate})(${JSON.stringify(name)})`, {
        window: { fortressRtc: { ice: { marks: {} } } },
        document: { body: { dataset: { fortressWebrtc: failure } } },
      });
      return { jsonValue: async () => value, dispose: async () => {} };
    },
    async evaluate() { throw new Error('controller released input after failure'); },
  };
  await assert.rejects(interruptIce([page], {}, 'cut'), /ended before IcePredicted.*gameplay_failed/);
});

// Value: a fast endpoint cannot release the final original until the slower one also completes its prediction.
test('recording tail release waits for both readiness and both completed predictions', async () => {
  const paused = () => {
    let resume;
    const waiting = new Promise(resolve => { resume = resolve; });
    return { waiting, resume };
  };
  const milestones = [0, 1].map(() => [paused(), paused()]);
  const pages = milestones.map(steps => {
    const sandbox = vm.createContext({ window: {}, document: { body: { dataset: {} } } });
    let wait = 0;
    return {
      sandbox,
      async waitForFunction(predicate) {
        await steps[wait++].waiting;
        assert.equal(vm.runInContext(`(${predicate.toString()})()`, sandbox), true);
      },
      async evaluate(operation) { return vm.runInContext(`(${operation.toString()})()`, sandbox); },
    };
  });
  const release = releaseRecordingTail(pages);
  const arrive = async (page, step, property, value) => {
    pages[page].sandbox.document.body.dataset[property] = value;
    milestones[page][step].resume();
    await new Promise(resolve => setImmediate(resolve));
  };
  await arrive(0, 0, 'fortressRecordingTailReady', 'true');
  assert.ok(pages.every(page => page.sandbox.window.fortressRecordingTailStep === undefined));
  await arrive(1, 0, 'fortressRecordingTailReady', 'true');
  assert.ok(pages.every(page => page.sandbox.window.fortressRecordingTailStep === true));
  await arrive(0, 1, 'fortressRecordingTail', '257');
  assert.ok(pages.every(page => page.sandbox.window.fortressRecordingTailReleased === undefined));
  await arrive(1, 1, 'fortressRecordingTail', '257');
  await release;
  assert.ok(pages.every(page => page.sandbox.window.fortressRecordingTailReleased === true));
});

// Value: the live sender cannot deliver a newer input before the recipient proves recovery at the held boundary.
test('asymmetric relay recovery waits for each endpoint before resuming gameplay', async () => {
  const milestones = [0, 1].map(() => {
    let release;
    const waiting = new Promise(resolve => { release = resolve; });
    return { waiting, release };
  });
  const pages = [0, 1].map(index => {
    const commands = [];
    return {
      commands,
      async evaluate(_operation, argument) {
        if (argument) commands.push(argument);
        else return `0000000${index}-0000-0000-0000-000000000000`;
      },
      async waitForFunction(_predicate, [key, base]) {
        if (key === 'fortressAsymmetricRecovered' && base === 144) await milestones[index].waiting;
        return { jsonValue: async () => true, dispose: async () => {} };
      },
    };
  });
  const sockets = new Map([0, 1].map(index => [index, {
    arm() {},
    observed: () => ({ paused: true, pending_bytes: 214 }),
    end() {},
  }]));
  const run = runAsymmetric(pages, sockets, 'changing');
  const has = (page, key) => page.commands.some(command => command[0] === key && command[1] === 144);
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(pages.every(page => has(page, 'fortressAsymmetricEnd')));
  assert.ok(pages.every(page => !has(page, 'fortressAsymmetricContinue')));
  milestones[1].release();
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(pages.every(page => !has(page, 'fortressAsymmetricContinue')));
  milestones[0].release();
  await run;
  assert.ok(pages.every(page => has(page, 'fortressAsymmetricContinue')));
});

// Value: download latency cannot extend gameplay; the real collector accepts only retained offline matches and restores storage methods on failure.
test('diagnostic downloads require an offline match that stays frozen throughout completion', async () => {
  const temporary = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'fortress-download-'));
  const filename = path.join(temporary, 'report.json');
  fs.writeFileSync(filename, '{"observed":true}');
  try {
    for (const mutation of ['none', 'live-before', 'frame', 'restores', 'state']) {
      const storage = () => {};
      const context = vm.createContext({ window: { fortressOnline: {
        state: mutation === 'live-before' ? 'playing' : 'offline', frame: 110, restores: 2,
      } }, Storage: class {}, IDBFactory: class {} });
      context.Storage.prototype.setItem = storage;
      context.IDBFactory.prototype.open = storage;
      let commands = 0, downloads = 0;
      const page = {
        async evaluate(operation) { return vm.runInContext(`(${operation.toString()})()`, context); },
        waitForEvent(kind) {
          assert.equal(kind, 'download');
          downloads++;
          return Promise.resolve({ suggestedFilename: () => 'fortress-diagnostics.json', async path() {
            await Promise.resolve();
            if (mutation === 'frame') context.window.fortressOnline.frame++;
            if (mutation === 'restores') context.window.fortressOnline.restores++;
            if (mutation === 'state') context.window.fortressOnline.state = 'playing';
            return filename;
          } });
        },
      };
      const result = collectDiagnostics([page], async (_page, kind) => { assert.equal(kind, 'diagnostics'); commands++; });
      if (mutation === 'none') {
        const reports = await result;
        assert.equal(reports.length, 1);
        assert.equal(reports[0].report.observed, true);
        assert.equal(reports[0].before.frame, reports[0].after.frame);
      } else {
        await assert.rejects(result, /diagnostic export (?:requires|advanced or resumed)/);
      }
      assert.equal(commands, mutation === 'live-before' ? 0 : 1);
      assert.equal(downloads, commands);
      assert.equal(context.Storage.prototype.setItem, storage);
      assert.equal(context.IDBFactory.prototype.open, storage);
    }
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

// Value: suspension duration follows the monotonic clock even when a timer callback runs early.
test('actual suspension wait cannot finish early after timer truncation', async () => {
  for (const milliseconds of [750, 2500]) {
    let ticks = 1000000000n;
    const waits = [];
    const elapsed = await pauseElapsed(milliseconds, () => ticks, async value => {
      waits.push(value);
      ticks += BigInt(value) * 1000000n - 198000n;
    });
    assert.ok(elapsed >= milliseconds * 1000, 'the actual pause must meet its strict observation threshold');
    assert.deepEqual(waits, [milliseconds, 1], 'an early callback rearms only the remaining duration');
  }
});

// Value: the browser publishes the elapsed time of its own sub-steps, including a rejected one.
test('browser sub-steps report their elapsed time', async () => {
  const timings = {};
  await measured(timings, 'replay_import_us', async () => { await new Promise(resolve => setTimeout(resolve, 5)); });
  assert.equal(typeof timings.replay_import_us, 'number');
  assert.ok(Number.isInteger(timings.replay_import_us) && timings.replay_import_us >= 0);
  await assert.rejects(measured(timings, 'failed_us', async () => { throw new Error('the sub-step failed'); }), /the sub-step failed/);
  assert.equal(typeof timings.failed_us, 'number');
  assert.ok(Number.isInteger(timings.failed_us) && timings.failed_us >= 0);
});

test('all constructed peer connections must close, including channel-free orphans', () => {
  class Connection {
    constructor() { this.connectionState = 'new'; this.iceConnectionState = 'new'; this.channels = []; }
    addEventListener() {}
    createDataChannel(label, options) {
      const channel = { label, ...options, readyState: 'open', maxPacketLifeTime: null, maxRetransmits: null,
        addEventListener() {}, send() {} };
      this.channels.push(channel);
      return channel;
    }
    close() { this.connectionState = 'closed'; this.channels.forEach(channel => { channel.readyState = 'closed'; }); }
  }
  global.WebSocket = class { send() {} };
  global.RTCPeerConnection = Connection;
  global.window = { RTCPeerConnection: Connection };
  try {
    instrument({ endpoint: 'wss://localhost', count: 2, index: 0, faults: false, corrupt: false, defaultFactory: false });
    const used = new window.RTCPeerConnection();
    const orphan = new window.RTCPeerConnection();
    used.createDataChannel('unreliable', { id: 3, negotiated: true, ordered: false });
    assert.equal(window.fortressResources.connections.length, 2);
    assert.equal(window.fortressResources.channels.length, 1);
    used.close();
    assert.equal(window.fortressResources.connections.every(connection => connection.connectionState === 'closed'), false);
    orphan.close();
    assert.equal(window.fortressResources.connections.every(connection => connection.connectionState === 'closed'), true);
  } finally {
    delete global.WebSocket;
    delete global.window;
    delete global.RTCPeerConnection;
  }
});

// Value: the process-death label must enter the room branch and the pre-close hold, not the ordinary gate.
test('process death routes the room lifecycle and the dedicated hold flag', () => {
  class Connection {}
  global.WebSocket = class { send() {} };
  global.RTCPeerConnection = Connection;
  global.window = { RTCPeerConnection: Connection };
  try {
    instrument({ endpoint: 'wss://localhost', count: 3, index: 2, faults: false, corrupt: false, defaultFactory: false,
      dropProcess: true });
    assert.equal(window.fortressDropProcess, true);
    assert.equal(window.fortressDropRoom, true);
    assert.equal(window.fortressDropProcessMissing, false);
    instrument({ endpoint: 'wss://localhost', count: 3, index: 2, faults: false, corrupt: false, defaultFactory: false,
      dropProcessMissing: true });
    assert.equal(window.fortressDropProcess, false);
    assert.equal(window.fortressDropRoom, true);
    assert.equal(window.fortressDropProcessMissing, true);
  } finally {
    delete global.WebSocket;
    delete global.window;
    delete global.RTCPeerConnection;
  }
});

// Value: protects=failed-room socket evidence; fails_when=context cleanup precedes capture; why_new=successful teardown tests omit rejection; seam=actual main in VM.
async function failedRoom(hung = false, pair = ['chromium', 'chromium'], physical = null) {
  const launches = [];
  const initializers = [];
  const versions = { chromium: '141.0.7390.37', firefox: '142.0.1', webkit: '27.2' };
  const label = physical ? 'relay-physical' : pair[0] === 'webkit' ? 'recording-asymmetric' : 'clean';
  const output = [];
  const timers = new Map();
  const delays = [];
  let serial = 0;
  const setTimer = (callback, delay) => { delays.push(delay); timers.set(++serial, callback); return serial; };
  const clearTimer = id => timers.delete(id);
  let closed = false;
  const original = new Error('original gameplay refusal');
  const snapshot = { phase: 'teardown', relay: { outbound: [{ envelope: 'ab' }] } };
  const dataset = { fortressFrame: '28' };
  if (physical) {
    dataset.fortressPhysicalSnapshot = JSON.stringify(snapshot);
    if (physical.published) dataset.fortressWebrtc = '{"passed":true}';
  }
  const page = {
    on() {}, async addInitScript(script, options) { initializers.push({ script, options }); },
    async goto() {}, async waitForFunction() {},
    evaluate(operation, argument) {
      if (operation.toString().includes('fortressResources')) {
        assert.equal(closed, false, 'capture must precede context destruction');
        if (hung) return new Promise(() => {});
        return Promise.resolve(vm.runInNewContext(`(${operation.toString()})(argument)`, { argument,
          performance: { now: () => 123 }, document: { body: { dataset } },
          window: { fortressRtc: { physicalRelay: physical ? {} : undefined, sent: 88, received: 77, dropped: 0, reordered: 0, pending: 0, active: 0,
            channels: [{ sent: 88, received: 77 }] }, fortressResources: {
            channels: [{ id: 3, label: 'unreliable', readyState: 'open', bufferedAmount: 17,
              ordered: false, maxPacketLifeTime: 1, maxRetransmits: null }],
            connections: [{ connectionState: 'closed', iceConnectionState: 'closed', signalingState: 'closed',
              get localDescription() { throw new Error('Peer connection is closed'); },
              get remoteDescription() { throw new Error('Peer connection is closed'); } },
              { connectionState: 'connected', iceConnectionState: 'connected', signalingState: 'stable',
                localDescription: { sdp: 'v=0\r\na=candidate:owned\r\n' }, remoteDescription: null }],
          } },
        }));
      }
      return Promise.resolve('ROOM');
    },
  };
  const browser = { version() { return '141.0.7390.37'; }, async close() {}, async newContext() {
    return { async newPage() { return page; }, async close() { closed = true; } };
  } };
  const server = { on() {}, listen(port, host, ready) { ready(); }, address() { return { port: 123 }; }, close(done) { done(); } };
  const moduleValue = { exports: {} };
  const fakeRequire = name => {
    if (name === './webrtc_display.cjs') return { async placeFirefox() { return { x: 0, y: 0 }; } };
    if (name === './webrtc_watchdog.cjs') return { boundedRoom: operation => operation(), async waitGameplay() { throw original; } };
    if (name === './webrtc_asymmetric.cjs') return { async runAsymmetric() { throw original; } };
    if (physical && name === './webrtc_physical.cjs') return { ...require(name), async bindPhysical() { return []; }, async runPhysical() {} };
    if (name === 'fake-playwright') return Object.fromEntries(Object.keys(versions).map(engine => [engine, { async launch(options) {
      launches.push({ engine, options });
      return { ...browser, version() { return versions[engine]; } };
    } }]));
    if (name === 'node:https') return { createServer() { return server; } };
    if (name === 'node:fs') return { readFileSync() { return ''; } };
    return require(name);
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'webrtc.cjs'), 'utf8') + '\nmodule.exports.main = main;', {
    module: moduleValue, require: fakeRequire, setTimeout: setTimer, clearTimeout: clearTimer,
    process: { argv: ['node', 'probe', '/export', 'ws://127.0.0.1:1/v3/ws', label],
      env: { FORTRESS_PLAYWRIGHT_PACKAGE: 'fake-playwright', FORTRESS_BROWSER_PAIR: JSON.stringify(pair),
        FORTRESS_WEBKIT_EXECUTABLE: '/pinned/webkit/pw_run.sh' } },
    console: { log() {}, error(value) { output.push(value); } },
  });
  const running = moduleValue.exports.main();
  if (hung) {
    for (let turn = 0; turn < 500 && timers.size < 2; turn++) await Promise.resolve();
    assert.equal(timers.size, 2, 'both pages start bounded diagnostics independently');
    assert.deepEqual(delays, [1000, 1000]);
    for (const callback of [...timers.values()]) callback();
  }
  await assert.rejects(running, error => error === original);
  assert.equal(timers.size, 0, 'capture timers are released');
  const failure = JSON.parse(output[0]);
  assert.equal(failure.failure, String(original));
  assert.deepEqual(launches.map(value => value.engine), pair);
  assert.equal(initializers.length, pair.length);
  for (const [index, { script, options }] of initializers.entries()) {
    if (pair[index] === 'webkit') assert.match(script.content, /"disableRenderLoop":true/);
    else if (physical) assert.match(script.content, /"physicalRelay":true/);
    else assert.equal(options.disableRenderLoop, false);
  }
  for (const value of launches) {
    assert.equal(value.options.headless, value.engine === 'chromium');
    if (value.engine === 'webkit') {
      assert.equal(value.options.executablePath, '/pinned/webkit/pw_run.sh');
      assert.equal(value.options.firefoxUserPrefs, undefined);
    }
    if (value.engine === 'firefox') assert.deepEqual(JSON.parse(JSON.stringify(value.options.firefoxUserPrefs)),
      { 'webgl.force-enabled': true, 'webgl.disabled': false, 'toolkit.shutdown.fastShutdownStage': 0 });
  }
  assert.deepEqual(failure.browsers, pair.map(name => ({ name, version: versions[name] })));
  assert.equal(failure.failed_rooms.length, 1);
  const peers = failure.failed_rooms[0].peers;
  assert.equal(peers.length, 2);
  for (const peer of peers) {
    if (physical) assert.deepEqual(peer.physical, snapshot);
    if (hung) assert.equal(peer.failure, 'diagnostic_timeout');
    else { assert.equal(peer.rtc.sent, 88); assert.equal(peer.rtc.received, 77);
      assert.equal(peer.rtc.connections[0].local_candidates, null);
      assert.deepEqual(peer.rtc.connections[1].local_candidates, ['a=candidate:owned']);
      assert.equal(peer.rtc.channels[0].buffered_amount, 17); assert.equal(peer.rtc.channels[0].ready_state, 'open'); }
  }
}

test('failed room captures live RTC counters before closing contexts and preserves the original rejection', () => failedRoom());

// Value: protects=frozen pre-cleanup relay bytes; fails_when=result publication hides the frozen receipt;
// why_new=live capture has been retired on both paths; seam=the actual browser failure handler.
for (const published of [false, true]) {
  test(`failed physical room reads frozen relay evidence with endpoint result=${published}`,
    () => failedRoom(false, ['chromium', 'chromium'], { published }));
}

test('browser pair selects independent Firefox launches with an available display', () => failedRoom(false, ['firefox', 'firefox']));
test('asymmetric recording launches two independent headed WebKit processes', () => failedRoom(false, ['webkit', 'webkit']));
test('mixed browser pair launches Chromium and Firefox separately', () => failedRoom(false, ['chromium', 'firefox']));

test('hung RTC diagnostics expire independently after one second without replacing the original rejection', () => failedRoom(true));
// Value: pressure must block one link only, preserve physical state, and end at the exact frame boundary.
test('mixed pressure keeps unrelated channels healthy and releases the same physical channel at frame sixteen', () => {
  class Channel {
    constructor(options) { Object.assign(this, options); this.nativeBuffered = 7; this.readyState = 'open'; this.sent = []; }
    get bufferedAmount() { return this.nativeBuffered; }
    addEventListener() {}
    send(bytes) { this.sent.push(bytes); }
  }
  class Connection {
    constructor() { this.connectionState = 'connected'; this.iceConnectionState = 'connected'; }
    addEventListener() {}
    createDataChannel(label, options) { return new Channel({ label, ...options }); }
  }
  global.RTCDataChannel = Channel;
  global.RTCPeerConnection = Connection;
  global.WebSocket = class { send() {} };
  global.window = { RTCPeerConnection: Connection };
  global.document = { body: { dataset: { fortressFrame: '3' } } };
  try {
    instrument({ count: 4, index: 0, mixed: true, mixedDefault: true, faults: false });
    const blocked = new window.RTCPeerConnection().createDataChannel('unreliable', { id: 3 });
    const healthy = new window.RTCPeerConnection().createDataChannel('unreliable', { id: 3 });
    assert.equal(blocked.label, 'fortress-residual-pressure');
    assert.equal(healthy.label, 'unreliable');
    assert.equal(blocked.bufferedAmount, 7);
    assert.equal(window.fortressResidualDirectPressure(), false);
    document.body.dataset.fortressFrame = '4';
    assert.equal(blocked.bufferedAmount, 262143);
    assert.equal(window.fortressResidualDirectPressure(), true);
    assert.equal(healthy.bufferedAmount, 7);
    assert.equal(blocked.readyState, 'open');
    const bytes = new Uint8Array([1, 2, 3]);
    healthy.send(bytes);
    assert.deepEqual(healthy.sent, [bytes]);
    document.body.dataset.fortressFrame = '15';
    assert.equal(blocked.bufferedAmount, 262143);
    assert.equal(window.fortressResidualDirectPressure(), true);
    document.body.dataset.fortressFrame = '16';
    assert.equal(blocked.bufferedAmount, 7);
    assert.equal(window.fortressResidualDirectPressure(), false);
    document.body.dataset.fortressFrame = '20';
    blocked.send(bytes);
    assert.deepEqual(blocked.sent, [bytes]);
    const rows = window.fortressRtc.channels;
    assert.equal(rows[0].blockedReads, 2);
    assert.equal(rows[0].mixedSent, 0);
    assert.equal(rows[0].restoredSent, 1);
    assert.equal(rows[1].mixedSent, 1);
    const socket = new WebSocket();
    socket.send('control');
    socket.send(bytes);
    assert.equal(window.fortressRtc.binarySent, 1);
    assert.equal(window.fortressMixedDefault, true);
  } finally {
    for (const name of ['window', 'document', 'WebSocket', 'RTCPeerConnection', 'RTCDataChannel']) delete global[name];
  }
});

// Value: physical outage closes only the correlated unreliable link at frame four, with actual close events.
test('physical close records the explicit channel handle even when payloads match', () => {
  class Channel {
    constructor(options) { Object.assign(this, options); this.readyState = 'open'; this.handlers = {}; }
    get bufferedAmount() { return 0; }
    addEventListener(name, handler) { this.handlers[name] = handler; }
    close() { this.readyState = 'closed'; this.handlers.close(); }
    send() { assert.equal(this.readyState, 'open'); }
  }
  class Connection {
    addEventListener() {}
    createDataChannel(label, options) { return new Channel({ label, ...options }); }
  }
  const context = { window: { RTCPeerConnection: Connection }, RTCPeerConnection: Connection,
    RTCDataChannel: Channel, WebSocket: class { send() {} }, document: { body: { dataset: { fortressFrame: '2' } } },
    ArrayBuffer, Uint8Array, console, performance };
  vm.runInNewContext(`(${instrument.toString()})({ endpoint: 'wss://localhost', count: 4, index: 0,
    mixed: true, physicalClose: true })`, context);
  const connection = new context.window.RTCPeerConnection();
  const first = connection.createDataChannel('unreliable', { id: 3 });
  const selected = connection.createDataChannel('unreliable', { id: 3 });
  first.send(new Uint8Array([1]));
  selected.send(new Uint8Array([1]));
  const records = context.window.fortressRtc.channels;
  context.document.body.dataset.fortressFrame = '4';
  selected.close();
  assert.equal(first.readyState, 'open');
  assert.equal(selected.readyState, 'closed');
  assert.equal(records[1].closeInitiatedFrame, 4);
  assert.equal(records[1].physicalCloseFrame, 4);
  assert.equal(records[0].blockedLink, false);
  assert.equal(records[1].blockedLink, true);
  assert.equal(records[1].blockedReads, 0);
  assert.equal(first.readyState, 'open', 'the outage cannot move to another healthy endpoint');
  context.document.body.dataset.fortressGameplayDone = 'true';
  first.close();
  assert.equal(records[0].physicalCloseFrame, null, 'teardown cannot manufacture outage evidence');
});


// Value: dependent browser instrumentation must initialize in one registration; Playwright leaves separate script order undefined.
test('online initialization registers once and initializes native RTC, sockets and delayed input in dependency order', async () => {
  const registrations = [];
  const page = { async addInitScript(operation, argument) { registrations.push({ operation, argument }); } };
  const options = { endpoint: 'wss://local.test', count: 2, index: 0, faults: false, corrupt: false, onlineCorrupt: true };
  await registerOnlineInit(page, options);
  assert.equal(registrations.length, 1);
  class Socket { static CLOSED = 3; constructor(url) { this.url = url; this.readyState = 1; } addEventListener() {} send() {} }
  class Connection {
    addEventListener() {}
    createDataChannel(label, configuration) {
      return { label, ...configuration, readyState: 'open', addEventListener() {}, send() {} };
    }
  }
  const context = vm.createContext({ WebSocket: Socket, RTCPeerConnection: Connection, RTCDataChannel: class {}, performance });
  context.window = context;
  for (const { operation, argument } of registrations.reverse()) {
    context.options = argument;
    vm.runInContext(`(${operation.toString()})(options)`, context);
  }
  assert.equal(context.fortressOnlineCorrupt, true);
  assert.equal(context.fortressOnlineDelayed, 0);
  assert.equal(context.fortressResources.websockets.length, 0);
  assert.equal(context.fortressResources.connections.length, 0);
  vm.runInContext(`new WebSocket('wss://local.test'); new RTCPeerConnection().createDataChannel('input', { id: 3 });`, context);
  assert.equal(context.fortressResources.websockets.length, 1);
  assert.equal(context.fortressResources.connections.length, 1);
  assert.equal(context.fortressResources.channels.length, 1);
  const source = fs.readFileSync(path.join(__dirname, 'online.cjs'), 'utf8');
  assert.equal((source.match(/await page\.addInitScript\(/g) || []).length, 1, 'the production registration boundary must stay singular');
  assert.equal((source.match(/await registerOnlineInit\(page,/g) || []).length, 1, 'each production page must use the controlled initializer');
});

// Value: a drop control cannot pass from an impossible or unrelated failure boundary.
test('drop corruption fails only at an actually compared active post-drop frame', () => {
  for (const frame of [8, 9, 10, 29, 30, 37]) {
    assert.equal(isDropCanonicalFailure({ passed: false, failure: {
      stage: 'peer_drop_gameplay', errors: [`peer_drop_canonical_${frame}`],
    } }), true);
  }
  for (const frame of ['1', '7', '38', '1000000', '08', '8junk']) {
    assert.equal(isDropCanonicalFailure({ passed: false, failure: {
      stage: 'peer_drop_gameplay', errors: [`peer_drop_canonical_${frame}`],
    } }), false);
  }
  for (const value of [null, {}, { passed: false, failure: { stage: 'peer_drop_gameplay', errors: ['peer_drop_unconfirmed'] } }])
    assert.equal(isDropCanonicalFailure(value), false);
});

// Value: the room-fence control must fail for its named post-fence step, not from an unrelated failure.
test('room departure control fails only at the post-fence continuation', () => {
  const row = { departed: false, room_fenced: true, fence_frame: 7, frames_submitted: 8,
    final_frame: 8, frames_after_fence: 1, continue_code: 0 };
  const failure = errors => ({ stage: 'peer_drop_room', errors, records: [row] });
  assert.equal(isRoomContinueFailure({ passed: false, failure: failure(['peer_drop_room_continued']) }), true);
  for (const errors of [[], ['peer_drop_room_continued', 'other'], ['peer_drop_room_fence']])
    assert.equal(isRoomContinueFailure({ passed: false, failure: failure(errors) }), false);
  for (const [field, value] of [['room_fenced', false], ['frames_submitted', 7], ['final_frame', 7],
    ['frames_after_fence', 0], ['continue_code', 1]]) {
    const changed = { ...row, [field]: value };
    assert.equal(isRoomContinueFailure({ passed: false,
      failure: { stage: 'peer_drop_room', errors: ['peer_drop_room_continued'], records: [changed] } }), false);
  }
  assert.equal(isRoomContinueFailure({ passed: false,
    failure: { stage: 'peer_drop_room', errors: ['peer_drop_room_continued'] } }), false);
  assert.equal(isRoomContinueFailure({ passed: false,
    failure: { stage: 'peer_drop_room', errors: ['peer_drop_room_continued'], records: [] } }), false);
  assert.equal(isRoomContinueFailure({ passed: false,
    failure: { stage: 'peer_drop_room', errors: ['peer_drop_room_continued'], records: [row, row] } }), false);
  assert.equal(isRoomContinueFailure({ passed: false,
    failure: { stage: 'peer_drop_room', errors: ['peer_drop_room_continued'], records: [null] } }), false);
  assert.equal(isRoomContinueFailure({ passed: false,
    failure: { stage: 'peer_drop_gameplay', errors: ['peer_drop_room_continued'], records: [row] } }), false);
  for (const value of [null, {}, { passed: true,
    failure: { stage: 'peer_drop_room', errors: ['peer_drop_room_continued'], records: [row] } }])
    assert.equal(isRoomContinueFailure(value), false);
});

// Value: the missing-event control must fail at the bounded fence/gate wait, not from an unrelated error.
test('process-death missing-event control fails only at the membership waits', () => {
  const survivor = { passed: false, failure: { stage: 'peer_drop_room_fence',
    errors: ['peer_drop_room_fence'], local_index: 0, records: [], uuid: '00000000-0000-0000-0000-000000000000', hold_ms: -1 } };
  const departing = { passed: false, failure: { stage: 'handshake',
    errors: ['peer_drop_room_gate'], local_index: 2, records: [], uuid: '00000000-0000-0000-0000-000000000002', hold_ms: 1234 } };
  assert.equal(isProcessMissingFailure(survivor, 'survivor'), true);
  assert.equal(isProcessMissingFailure(departing, 'departing'), true);
  for (const [value, role] of [[survivor, 'departing'], [departing, 'survivor']])
    assert.equal(isProcessMissingFailure(value, role), false);
  for (const errors of [[], ['peer_drop_room_fence', 'x'], ['peer_drop_room_gate']])
    assert.equal(isProcessMissingFailure({ ...survivor, failure: { ...survivor.failure, errors } }, 'survivor'), false);
  for (const records of [undefined, [{}]])
    assert.equal(isProcessMissingFailure({ ...survivor, failure: { ...survivor.failure, records } }, 'survivor'), false);
  for (const [field, value] of [['local_index', 2], ['local_index', 3], ['local_index', true],
    ['uuid', ''], ['uuid', null], ['stage', 'handshake']])
    assert.equal(isProcessMissingFailure({ ...survivor, failure: { ...survivor.failure, [field]: value } }, 'survivor'), false);
  for (const [field, value] of [['local_index', 0], ['local_index', 1], ['uuid', ''],
    ['hold_ms', -1], ['hold_ms', true], ['stage', 'peer_drop_room_fence'], ['stage', 'gameplay']])
    assert.equal(isProcessMissingFailure({ ...departing, failure: { ...departing.failure, [field]: value } }, 'departing'), false);
  assert.equal(isProcessMissingFailure({ ...survivor, passed: true }, 'survivor'), false);
  for (const value of [null, {}, { passed: false }])
    assert.equal(isProcessMissingFailure(value, 'survivor'), false);
});

// Value: actual browser teardown waits for signaling closure before contexts can hide leaked sockets.
test('drop teardown includes every tracked signaling socket', () => {
  const context = vm.createContext({ window: { fortressResources: {
    channels: [{ readyState: 'closed' }], connections: [{ connectionState: 'closed' }],
  }, fortressSockets: [{ socket: { readyState: 3 } }] }, WebSocket: { CLOSED: 3 } });
  const closed = requireSockets => vm.runInContext(`(${resourcesClosed.toString()})(${requireSockets})`, context);
  assert.equal(closed(true), true);
  for (const state of [0, 1, 2]) {
    context.window.fortressSockets.push({ socket: { readyState: state } });
    assert.equal(closed(true), false, 'an orphan or closing socket must keep the wait active');
    assert.equal(closed(false), true, 'ordinary transport modes retain their established gate');
    context.window.fortressSockets.pop();
  }
  context.window.fortressSockets = [];
  assert.equal(closed(true), false, 'an absent socket inventory cannot prove drop teardown');
  context.window.fortressSockets = [{ socket: { readyState: 3 } }];
  context.window.fortressResources.channels[0].readyState = 'open';
  assert.equal(closed(true), false);
  context.window.fortressResources.channels[0].readyState = 'closed';
  context.window.fortressResources.connections[0].connectionState = 'connected';
  assert.equal(closed(true), false);
});

function simulatedDeparture(mutation, relayOnly = false) {
  let ticks = 0;
  const events = [];
  const roundTrips = new Set();
  const contexts = Array.from({ length: 3 }, (_, index) => {
    const mustClose = relayOnly || index === 2;
    const broken = index === (relayOnly ? 0 : 2);
    const channels = Array.from({ length: mustClose ? mutation === 'short-inventory' && broken ? 5 : 6 : 0 }, () => ({ readyState: 'open' }));
    const connections = Array.from({ length: mustClose ? 4 : 0 }, () => ({ connectionState: 'connected', close() {
      assert.equal(events.filter(event => event.startsWith('paused')).length, 3, 'every endpoint must stop service before close');
      events.push('close');
      this.connectionState = 'closed';
      if (mutation === 'slow-close') ticks = 3000;
      if (!broken || !['channel-open', 'late-close'].includes(mutation)) {
        for (const channel of channels) channel.readyState = 'closed';
      }
    } }));
    const document = { body: { dataset: { fortressFrame: mutation === 'advanced' && index === 0 ? '7' : '6', fortressDropReady: 'true' } } };
    const window = { fortressDropGo: mutation === 'released' && index === 0, fortressRtc: {}, fortressResources: { channels, connections } };
    Object.defineProperty(window, 'fortressDropArm', { set() {
      assert.equal(events.filter(event => event.startsWith('ready')).length, 3, 'slow readiness completes before service is stopped');
      events.push(`armed${index}`);
      if (index === 2 && ['late-pause', 'not-paused'].includes(mutation)) return;
      document.body.dataset.fortressDropPaused = 'true';
      events.push(`paused${index}`);
    } });
    const pageClock = () => ticks + 100 * index;
    return vm.createContext({ window, document, performance: { now: () => mutation === 'quantized-release' ? Math.floor(pageClock() / 2) * 2 : pageClock() },
      requestAnimationFrame: callback => queueMicrotask(() => {
        ticks = 3000;
        if (mutation === 'late-pause') document.body.dataset.fortressDropPaused = 'true';
        if (mutation === 'late-close') channels.forEach(channel => { channel.readyState = 'closed'; });
        callback();
      }) });
  });
  const pages = contexts.map((context, index) => ({
    async evaluate(operation, argument) {
      const source = operation.toString();
      const ready = source.includes('fortressDropReady');
      const arm = source.includes('fortressDropArm');
      const close = source.includes('connection.close()');
      const release = source.includes('fortressDropGo = true');
      if (ready) {
        if (mutation === 'slow-readiness' && index === 2) {
          await new Promise(resolve => setImmediate(resolve));
          ticks += 6000;
        }
        if (mutation === 'quantized-release' && index === 2) {
          await new Promise(resolve => setImmediate(resolve));
          ticks = 1;
        }
        events.push(`ready${index}`);
      } else if (!roundTrips.has(source)) {
        roundTrips.add(source);
        // Charge once per serialized controller-to-browser boundary, regardless of parallel pages.
        if (mutation === 'serial-overhead') ticks += 600;
        if (mutation === 'slow-boundaries' && (arm || close)) ticks += 1000;
      }
      if ((mutation === 'late-arm' && arm) || (mutation === 'late-release' && release)) {
        await Promise.resolve();
        ticks = 3000;
      }
      if (mutation === 'quantized-release' && release) {
        await Promise.resolve();
        ticks = 3001;
      }
      if (release) events.push(`release-dispatched${index}`);
      context.argument = argument;
      const result = await vm.runInContext(`(${source})(argument)`, context);
      if (mutation === 'late-close-reply' && close) ticks = 3000;
      if (release && context.window.fortressDropGo) {
        assert.ok(contexts.every(({ window }) => window.fortressResources.channels.every(channel => channel.readyState === 'closed')),
          'release must follow actual RTC closure');
        events.push(`released${index}`);
      }
      return result;
    },
    async waitForFunction(operation, argument) {
      if (!await this.evaluate(operation, argument)) throw new Error('condition not reached');
    },
  }));
  return { contexts, events, run: () => closeDepartingRtc(pages, () => ticks, relayOnly) };
}

// Value: readiness stays live, and pause, close and release fit the original shared deadline.
test('physical departure separates slow readiness from the bounded quiet close phase', async () => {
  for (const mutation of ['none', 'slow-readiness', 'slow-boundaries', 'serial-overhead']) {
    const { contexts, events, run } = simulatedDeparture(mutation);
    await run();
    assert.deepEqual(JSON.parse(JSON.stringify(contexts[2].window.fortressRtc.departure)), {
      frame: 6, survivor_frames: [6, 6], connections_created: 4, channels_created: 6, connections_closed: 4, channels_closed: 6,
    });
    assert.equal(events.filter(event => event.startsWith('released')).length, 3);
  }
});

// Value: an invalid or late observation never dispatches release, and a delayed release cannot mutate the page.
test('physical departure rejects invalid and late browser observations', async () => {
  for (const [mutation, reason] of [
    ['advanced', /endpoint advanced/], ['released', /endpoint advanced/], ['not-paused', /pause deadline/],
    ['channel-open', /close deadline/], ['short-inventory', /departure incomplete/], ['late-arm', /arm deadline/],
    ['late-pause', /pause deadline/], ['late-close', /close deadline/], ['late-close-reply', /phase deadline/],
    ['late-release', /release deadline/],
  ]) {
    const { contexts, events, run } = simulatedDeparture(mutation);
    await assert.rejects(run(), reason, mutation);
    assert.ok(contexts.every(context => context.window.fortressRtc.departure === undefined), mutation);
    assert.ok(events.every(event => !event.startsWith('released')), mutation);
    if (mutation !== 'late-release') assert.ok(events.every(event => !event.startsWith('release-dispatched')), mutation);
  }
});

// Value: a slow close cannot cause other connection mutations after the cutoff.
test('physical departure fences each close at the deadline', async () => {
  const slowClose = simulatedDeparture('slow-close');
  await assert.rejects(slowClose.run(), /close deadline/);
  assert.equal(slowClose.events.filter(event => event === 'close').length, 1);
});

// Value: a coarse page clock cannot admit release at the controller deadline.
test('physical departure fences release with a coarse page clock', async () => {
  const coarseClock = simulatedDeparture('quantized-release');
  await assert.rejects(coarseClock.run(), /release deadline/);
  assert.ok(coarseClock.contexts.every(({ window }) => !window.fortressDropGo && window.fortressRtc.departure === undefined));
});

// Value: an empty room cannot pass through the pause and close barriers.
test('physical departure requires exactly three endpoints', async () => {
  await assert.rejects(closeDepartingRtc([]), /requires three pages/);
});

// Value: relay agreement cannot start until every endpoint loses every direct path.
test('relay departure closes every endpoint before releasing any gameplay', async () => {
  const complete = simulatedDeparture('none', true);
  await complete.run();
  assert.ok(complete.contexts.every(({ window }) => window.fortressRtc.departure.channels_closed === 6));
  const broken = simulatedDeparture('channel-open', true);
  await assert.rejects(broken.run(), /close deadline/);
  assert.ok(broken.events.every(event => !event.startsWith('release-dispatched')));
  assert.ok(broken.contexts.every(({ window }) => window.fortressRtc.departure === undefined));
});

// Value: a lost inventory answer must retry exact owned bytes through the real channel send wrapper.
test('peer-drop answer loss drops one inventory report and passes its exact retry', () => {
  const sent = [];
  class Connection {
    addEventListener() {}
    createDataChannel(label, options) {
      return { label, ...options, addEventListener() {}, send(bytes) { sent.push(new Uint8Array(bytes).slice()); } };
    }
  }
  global.WebSocket = class { send() {} };
  global.RTCPeerConnection = Connection;
  global.window = { RTCPeerConnection: Connection };
  global.document = { body: { dataset: { fortressFrame: '7' } } };
  try {
    instrument({ endpoint: 'wss://localhost', count: 3, index: 1, peerDrop: true, dropAnswer: true });
    const channel = new window.RTCPeerConnection().createDataChannel('unreliable', { id: 3 });
    const packet = new Uint8Array(104);
    packet.set([70, 82, 71, 80, 3, 0, 12, 0]);
    packet[40] = 60;
    packet[44] = 2;
    packet[45] = 1;
    const ready = packet.slice(); ready[45] = 2;
    channel.send(ready);
    channel.send(packet);
    assert.equal(sent.length, 1, 'the inventory report must be lost at the physical send boundary');
    const changed = packet.slice(); changed[52] = 1;
    channel.send(changed);
    assert.equal(window.fortressRtc.answerLoss.retries, 0, 'another operation cannot count as retry evidence');
    channel.send(packet.buffer);
    packet[55] = 9;
    assert.equal(sent.length, 3);
    assert.equal(window.fortressRtc.answerLoss.dropped, 1);
    assert.equal(window.fortressRtc.answerLoss.retries, 1);
    assert.equal(window.fortressRtc.answerLoss.packet, Buffer.from(sent[2]).toString('hex'));
  } finally {
    delete global.WebSocket;
    delete global.window;
    delete global.RTCPeerConnection;
    delete global.document;
  }
});

// Value: actual original inputs remain held until prediction, across retries and room reuse.
function predictionFixture() {
  const sent = [], timers = [];
  class Channel {
    constructor() { this.id = 3; this.readyState = 'open'; }
    addEventListener() {}
    send(bytes) { sent.push(Array.from(bytes)); }
    get bufferedAmount() { return 0; }
  }
  class Connection { createDataChannel() { return new Channel(); } }
  const source = fs.readFileSync(path.join(__dirname, 'online.cjs'), 'utf8');
  const code = source.slice(source.indexOf('function delayedInputs()'), source.indexOf('\nfunction instrumentSockets()'));
  const context = vm.createContext({ window: { fortressOnline: { room: 'FIRST', room_id: 'room-first', session_id: '01'.repeat(16),
    game_lifetime: 1, predicted_frame: -1, predicted_lifetime: 0 } }, RTCPeerConnection: Connection, RTCDataChannel: Channel,
    setTimeout(callback) { timers.push(callback); }, Uint8Array, ArrayBuffer });
  vm.runInContext(`${code}; delayedInputs();`, context);
  return { context, sent, timers, createChannel: () => new Connection().createDataChannel(), channel: new Connection().createDataChannel(), window: context.window };
}
const predictionInput = () => { const bytes = new Uint8Array(25); bytes.set([70, 82, 71, 80, 3, 0, 3, 0]); bytes.fill(1, 8); return bytes; };

test('prediction barrier owns exact originals and blocks retries until explicit predicted-step release', () => {
  const f = predictionFixture();
  assert.ok(f.window.fortressPredictionGate, 'online input delay needs an explicit prediction barrier');
  const gate = f.window.fortressPredictionGate;
  gate.arm({ room: 'FIRST', room_id: 'room-first' });
  const original = predictionInput();
  for (let i = 0; i < 26; i++) f.channel.send(original);
  original[8] = 9;
  f.timers.forEach(callback => callback());
  assert.equal(f.sent.length, 0, 'elapsed timers and retransmission count cannot release an original');
  const handshake = predictionInput(); handshake[6] = 1;
  f.channel.send(handshake);
  assert.equal(f.sent.length, 1, 'handshake/control remains live');
  assert.throws(() => gate.release(), /prediction/);
  assert.equal(f.sent.length, 1);
  Object.assign(f.window.fortressOnline, { predicted_frame: 2, predicted_lifetime: 1 });
  gate.release();
  assert.equal(f.sent.length, 27);
  assert.ok(f.sent.slice(1).every(packet => packet[8] === 1), 'sender mutation cannot alter held originals');
  assert.equal(gate.summary().released, 26);
  assert.throws(() => gate.release(), /inactive/);
  Object.assign(f.window.fortressOnline, { game_lifetime: 2, predicted_frame: -1, predicted_lifetime: 0 });
  gate.arm({ room: 'FIRST', room_id: 'room-first' });
  assert.equal(gate.summary().released, 0);
  f.channel = f.createChannel();
  f.channel.send(predictionInput());
  assert.equal(f.sent.length, 27, 'a new room has its own active barrier');
  f.channel.readyState = 'closed';
  Object.assign(f.window.fortressOnline, { predicted_frame: 2, predicted_lifetime: 2 });
  assert.throws(() => gate.release(), /closed/);
  assert.equal(f.sent.length, 27, 'a closed old channel cannot publish successful delivery');
});

test('prediction barrier fails closed on packet and byte capacity and cannot reset pending work', () => {
  for (const size of [25, 65536]) {
    const f = predictionFixture(), gate = f.window.fortressPredictionGate;
    assert.ok(gate);
    gate.arm({ room: 'FIRST', room_id: 'room-first' });
    const packet = new Uint8Array(size); packet.set(predictionInput());
    const limit = Math.min(256, Math.floor(262144 / size));
    for (let i = 0; i < limit; i++) f.channel.send(packet);
    assert.throws(() => gate.arm(), /active/);
    assert.throws(() => f.channel.send(packet), /capacity/);
    assert.equal(f.sent.length, 0);
    Object.assign(f.window.fortressOnline, { predicted_frame: 2, predicted_lifetime: 1 });
    assert.throws(() => gate.release(), /capacity/);
    assert.equal(f.sent.length, 0);
  }
});

// Value: new physical channels cannot reuse an old room's predicted callback or readiness.
test('prediction barrier rejects stale and replaced room lifetimes before physical delivery', () => {
  const f = predictionFixture(), gate = f.window.fortressPredictionGate;
  const first = { room: 'FIRST', room_id: 'room-first', session_id: '01'.repeat(16), game_lifetime: 1, predicted_frame: -1, predicted_lifetime: 0 };
  f.window.fortressOnline = first;
  gate.arm({ room: first.room, room_id: first.room_id });
  f.channel.send(predictionInput());
  first.predicted_frame = 2; first.predicted_lifetime = 1;
  gate.release();
  f.channel.readyState = 'closed';
  assert.throws(() => gate.arm({ room: 'SECOND', room_id: 'room-second' }), /lifetime|room|prediction/);
  assert.equal(f.sent.length, 1);
  f.window.fortressOnline = { ...first, room: 'SECOND', room_id: 'room-second', session_id: '02'.repeat(16),
    game_lifetime: 2, predicted_frame: -1, predicted_lifetime: 0 };
  gate.arm({ room: 'SECOND', room_id: 'room-second' });
  const replacement = f.createChannel();
  const packet = predictionInput(); packet.fill(2, 8, 24);
  replacement.send(packet);
  f.window.fortressOnline = { ...first };
  assert.throws(() => gate.release(), /lifetime|room/);
  assert.equal(f.sent.length, 1, 'old callback cannot release the replacement channel');
});

// Value: a current callback cannot authorize original bytes or physical channels from another session.
test('prediction barrier rejects old channels, old packet sessions, and old callback lifetimes', () => {
  for (const stale of ['channel', 'packet', 'callback']) {
    const f = predictionFixture(), gate = f.window.fortressPredictionGate;
    Object.assign(f.window.fortressOnline, { room: 'SECOND', room_id: 'room-second', session_id: '02'.repeat(16), game_lifetime: 2 });
    gate.arm({ room: 'SECOND', room_id: 'room-second' });
    const channel = stale === 'channel' ? f.channel : f.createChannel();
    const packet = predictionInput();
    if (stale !== 'packet') packet.fill(2, 8, 24);
    if (stale !== 'callback') assert.throws(() => channel.send(packet), /lifetime/);
    else {
      channel.send(packet);
      Object.assign(f.window.fortressOnline, { predicted_frame: 2, predicted_lifetime: 1 });
      assert.throws(() => gate.release(), /prediction/);
      Object.assign(f.window.fortressOnline, { predicted_lifetime: 2 });
      gate.release();
      assert.equal(f.sent.length, 1, 'a fresh callback on the matching lifetime is the green control');
    }
    if (stale !== 'callback') assert.equal(f.sent.length, 0);
  }
});

// Value: real retries between browser evaluations must enter the same atomic release receipt.
test('prediction release receipt includes originals arriving after the prediction wait', async () => {
  const source = fs.readFileSync(path.join(__dirname, 'online.cjs'), 'utf8');
  const start = source.indexOf('      const prediction = await Promise.all(');
  const end = source.indexOf('      await Promise.all(pages.map(page => wait(page, target =>', start);
  assert.ok(start >= 0 && end > start);
  const fixtures = [predictionFixture(), predictionFixture()];
  for (const f of fixtures) {
    f.window.fortressPredictionGate.arm({ room: 'FIRST', room_id: 'room-first' });
    f.channel.send(predictionInput());
    Object.assign(f.window.fortressOnline, { predicted_frame: 2, predicted_lifetime: 1 });
  }
  const pages = fixtures.map(f => ({ async evaluate(operation, argument) {
    // A real original/retry can enter on every browser turn while the host awaits evaluations.
    if (f.window.fortressPredictionGate.active) f.channel.send(predictionInput());
    const result = vm.runInContext(`(${operation.toString()})(${JSON.stringify(argument)})`, f.context);
    if (f.window.fortressPredictionGate.active) f.channel.send(predictionInput());
    return result;
  } }));
  const execute = new (Object.getPrototypeOf(async function() {}).constructor)('pages', `${source.slice(start, end)}; return prediction;`);
  const receipts = await execute(pages);
  receipts.forEach((receipt, index) => {
    assert.ok(receipt.before.pending >= 2, 'receipt includes the input arriving after prediction readiness');
    assert.equal(receipt.after.released, receipt.before.pending, 'capture and release have no intervening browser turn');
    assert.equal(fixtures[index].sent.length, receipt.after.released);
    assert.equal(receipt.after.pending, 0);
  });
});

// Value: both physical second directions must already be active when corrupt rollback first unblocks.
test('corrupt control sets both physical second directions before either original release', async () => {
  const source = fs.readFileSync(path.join(__dirname, 'online.cjs'), 'utf8');
  const start = source.indexOf('      // Keep handshake service live while originals are held.');
  const end = source.indexOf('      if (round === 3 && !corrupt)', start);
  assert.ok(start >= 0 && end > start);
  const fixtures = [predictionFixture(), predictionFixture()];
  const keys = [new Set(['KeyD']), new Set(['KeyW'])];
  let predictionWaits = 0;
  const pages = fixtures.map((f, index) => ({
    keyboard: {
      async up(key) { assert.equal(predictionWaits, 2); await Promise.resolve(); keys[index].delete(key); },
      async down(key) { assert.equal(predictionWaits, 2); await Promise.resolve(); keys[index].add(key); },
    },
    async evaluate(operation, argument) {
      assert.ok(keys[0].has('KeyS') && keys[1].has('KeyA'), 'both second physical keys precede every release');
      assert.ok(!keys[0].has('KeyD') && !keys[1].has('KeyW'), 'first physical directions have ended');
      return vm.runInContext(`(${operation.toString()})(${JSON.stringify(argument)})`, f.context);
    },
  }));
  for (const f of fixtures) {
    f.window.fortressPredictionGate.arm({ room: 'FIRST', room_id: 'room-first' });
    f.channel.send(predictionInput());
    Object.assign(f.window.fortressOnline, { predicted_frame: 2, predicted_lifetime: 1 });
  }
  const wait = async () => { predictionWaits++; };
  const execute = new (Object.getPrototypeOf(async function() {}).constructor)(
    'pages', 'wait', 'corrupt', `${source.slice(start, end)}; return prediction;`);
  const receipts = await execute(pages, wait, true);
  assert.equal(receipts.length, 2);
  fixtures.forEach(f => assert.equal(f.sent.length, 1, 'the actual held original was released'));
});

// Value: repeated relay refusal must preserve actual socket state and stop exactly after queue reuse.
test('recording pressure follows relay turns and keeps the direct path blocked through final receipt', () => {
  class Socket {
    static OPEN = 1;
    constructor() { this.readyState = 1; this.nativeBuffered = 7; this.sent = []; }
    get bufferedAmount() { return this.nativeBuffered; }
    addEventListener() {}
    send(bytes) { if (this.refuseSend) throw new Error('socket send refused'); this.sent.push(bytes); }
  }
  class Channel extends Socket {
    constructor(options) { super(); Object.assign(this, options); }
    get bufferedAmount() { return this.nativeBuffered; }
  }
  class Connection {
    constructor() { this.connectionState = 'connected'; this.iceConnectionState = 'connected'; }
    addEventListener() {}
    createDataChannel(label, options) { return new Channel({ label, ...options }); }
  }
  global.RTCDataChannel = Channel;
  global.RTCPeerConnection = Connection;
  global.WebSocket = Socket;
  global.window = { RTCPeerConnection: Connection };
  global.document = { body: { dataset: { fortressFrame: '3' } } };
  try {
    instrument({ count: 2, index: 1, mixed: true, recordingPressure: true, faults: false });
    const channel = new window.RTCPeerConnection().createDataChannel('unreliable', { id: 3 });
    const socket = new window.WebSocket();
    window.fortressRelayRefused = true;
    assert.equal(socket.bufferedAmount, 7);
    assert.equal(channel.bufferedAmount, 7);
    for (const frame of [4, 128, 129, 252]) {
      document.body.dataset.fortressFrame = String(frame);
      assert.equal(socket.bufferedAmount, 262144);
      assert.equal(channel.bufferedAmount, 262144);
      window.fortressRelayRefused = false;
      assert.equal(socket.bufferedAmount, 7);
      window.fortressRelayRefused = true;
    }
    assert.equal(window.fortressRtc.relayBlockedReads, 4);
    assert.equal(window.fortressRtc.relayPostWrapBlockedReads, 2);
    document.body.dataset.fortressFrame = '253';
    assert.equal(socket.bufferedAmount, 7);
    assert.equal(channel.bufferedAmount, 262144);
    document.body.dataset.fortressFrame = '256';
    assert.equal(socket.bufferedAmount, 7);
    assert.equal(channel.bufferedAmount, 262144);
    document.body.dataset.fortressFrame = '257';
    assert.equal(channel.bufferedAmount, 7);
    assert.equal(socket.readyState, 1);
    assert.equal(window.fortressArmRecordingHead('0102'), true);
    window.fortressRecordingTurn = 12;
    socket.send(new Uint8Array([0, 1, 2]));
    assert.deepEqual(window.fortressRtc.recordingRelaySends, []);
    socket.refuseSend = true;
    assert.throws(() => socket.send(new Uint8Array([1, 2])), /socket send refused/);
    assert.deepEqual(window.fortressRtc.recordingRelaySends, []);
    socket.refuseSend = false;
    socket.readyState = 2;
    socket.send(new Uint8Array([1, 2]));
    assert.deepEqual(window.fortressRtc.recordingRelaySends, []);
    socket.readyState = Socket.OPEN;
    socket.send(Uint8Array.from([0, 1, 2, 0]).subarray(1, 3));
    assert.deepEqual(window.fortressRtc.recordingRelaySends, [{ turn: 12, wire: '0102', first: true }]);
    socket.send(new Uint8Array([1, 2]));
    assert.equal(window.fortressRtc.recordingRelaySends.length, 1);
    assert.equal(socket.sent.length, 4);
    socket.send(new Uint8Array([4, 5]));
    assert.equal(window.fortressArmRecordingHead('0405'), false);
    window.fortressRecordingRefusedHead = '0405';
    window.fortressRecordingTurn = 18;
    socket.send(new Uint8Array([4, 5]));
    assert.equal(window.fortressRtc.recordingRelaySends.length, 1, 'a prior identical send can explain the receiver receipt');
    document.body.dataset.fortressFrame = '256';
    const terminal = new Uint8Array(135).subarray(1, 134);
    terminal.set(Buffer.from('FSR1'));
    terminal[63] = 3;
    terminal[102] = 1; // Little-endian frame 256.
    terminal[109] = 1;
    socket.refuseSend = true;
    assert.throws(() => socket.send(terminal), /socket send refused/);
    assert.equal(window.fortressRtc.recordingFinalRelaySend, null);
    socket.refuseSend = false;
    window.fortressRecordingTailReleased = true;
    window.fortressRecordingTurn = 19;
    socket.send(terminal);
    const tail = { turn: 19, wire: Buffer.from(terminal).toString('hex'), released: true };
    assert.deepEqual(window.fortressRtc.recordingFinalRelaySend, tail);
    window.fortressRecordingTurn = 20;
    socket.send(terminal);
    assert.deepEqual(window.fortressRtc.recordingFinalRelaySend, tail);
    document.body.dataset.fortressFrame = '129';
    const observedRefusals = window.fortressRtc.relayPostWrapBlockedReads;
    for (let index = 0; index < 1024; index++) socket.send(Uint8Array.from([8, index >> 8, index & 255]));
    assert.equal(window.fortressRtc.relayPostWrapBlockedReads, observedRefusals, 'telemetry reads the native buffer without incrementing refusals');
    assert.equal(window.fortressRtc.maximumRelayBuffered, 7);
    assert.equal(window.fortressRtc.captureError, true);
    assert.equal(window.fortressArmRecordingHead('0607'), false);
  } finally {
    delete global.WebSocket;
    delete global.window;
    delete global.RTCPeerConnection;
    delete global.RTCDataChannel;
    delete global.document;
  }
});

// Value: main's rejection retains exact operation and cleanup objects; stderr alone can conceal a replaced rejection.
for(const runner of ['online','webrtc']) for(const cleanup of ['none','browser','server','both']) {
  test(`${runner} main retains operation identity with ${cleanup} cleanup failure`, async()=>{
    const original=new Error('original operation');
    const browserErrors=[new Error('browser zero cleanup'),new Error('browser one cleanup')];
    const serverError=new Error('server cleanup');
    const trace=[],moduleValue={exports:{}};
    const server={on(){},listen(_port,_host,ready){ready();},address(){return{port:123};},close(done){
      Promise.resolve().then(()=>{trace.push('server');done(['server','both'].includes(cleanup)?serverError:undefined);});
    }};
    let launched=0;
    const engines={chromium:{async launch(){
      const index=launched++;
      return{version:()=> 'fixture',newContext:async()=>{throw original;},close:async()=>{
        await Promise.resolve();trace.push('browser '+index);
        if(['browser','both'].includes(cleanup))throw browserErrors[index];
      }};
    }}};
    const fakeRequire=name=>{
      if(name==='fake-playwright')return engines;
      if(name==='node:https')return{createServer:()=>server};
      if(name==='node:fs')return{readFileSync:()=>''};
      if(name==='./online_host.cjs')return{createHost:async()=>({server,proxyPairs:new Set(),proxy:{}})};
      if(name==='./webrtc.cjs')return{instrument:function instrument(){}};
      if(name==='./webrtc_watchdog.cjs')return{boundedRoom:operation=>operation()};
      return require(name);
    };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,runner+'.cjs'),'utf8')+'\nmodule.exports.main=main;',{
      module:moduleValue,require:fakeRequire,console:{log(){},error(){}},
      process:{argv:['node','probe','/export','ws://127.0.0.1:1/v3/ws','clean'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'}},
    });
    await assert.rejects(moduleValue.exports.main(),error=>{
      if(cleanup==='none')assert.equal(error,original);
      else{
        const expected=[original];
        if(['browser','both'].includes(cleanup))expected.push(...browserErrors.slice(0,launched));
        if(['server','both'].includes(cleanup))expected.push(serverError);
        assert.deepEqual(Array.from(error.errors),expected,'aggregate must retain every original object in causal order');
      }
      return true;
    });
    assert.deepEqual(trace,[...Array.from({length:launched},(_value,index)=>'browser '+index),'server']);
  });
}

// Value: opaque rejections and failing diagnostic output must not replace operation or cleanup causes.
for(const location of ['online','webrtc','room']) for(const kind of ['error','opaque','undefined','number','coercion']) {
  for(const diagnosticFails of [false,true,'json']) for(const cleanupFails of [false,true]) {
    test(`${location} preserves ${kind} causes with diagnostic=${diagnosticFails} cleanup=${cleanupFails}`,async()=>{
      const originalFormatting=new Error('original formatting'),cleanupFormatting=new Error('cleanup formatting'),calls={original:0,cleanup:0};
      const makeReason=label=>{
        if(kind==='coercion')return{[Symbol.toPrimitive](){calls[label]++;throw label==='original'?originalFormatting:cleanupFormatting;}};
        return kind==='opaque'?Object.create(null):(kind==='undefined'?undefined:(kind==='number'?7:new Error(label)));
      };
      const original=makeReason('original'),cleanup=makeReason('cleanup'),diagnostic=new Error('diagnostic');
      const trace=[],moduleValue={exports:{}};
      let serial=0;
      const server={on(){},listen(_port,_host,ready){ready();},address(){return{port:123};},close(done){trace.push('server');done();}};
      const engines={chromium:{async launch(){
        const index=serial++;
        return{version:()=> 'fixture',newContext:async()=>{
          if(location!=='room')throw original;
          return{newPage:async()=>{throw original;},close:async()=>{trace.push('context');if(cleanupFails)throw cleanup;}};
        },close:async()=>{trace.push('browser '+index);if(location!=='room'&&cleanupFails)throw cleanup;}};
      }}};
      const fakeRequire=name=>{
        if(name==='fake-playwright')return engines;
        if(name==='node:https')return{createServer:()=>server};
        if(name==='node:fs')return{readFileSync:()=>''};
        if(name==='./online_host.cjs')return{createHost:async()=>({server,proxyPairs:new Set(),proxy:{}})};
        if(name==='./webrtc.cjs')return{instrument:function instrument(){}};
        if(name==='./webrtc_watchdog.cjs')return{boundedRoom:operation=>operation()};
        return require(name);
      };
      const runner=location==='online'?'online':'webrtc';
      vm.runInNewContext(fs.readFileSync(path.join(__dirname,runner+'.cjs'),'utf8')+'\nmodule.exports.main=main;',{
        module:moduleValue,require:fakeRequire,JSON:diagnosticFails==='json'?{parse:JSON.parse,stringify(){throw diagnostic;}}:JSON,
        console:{log(){},error(){if(diagnosticFails===true)throw diagnostic;}},
        process:{argv:['node','probe','/export','ws://127.0.0.1:1/v3/ws','clean'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'}},
      });
      const flatten=value=>value&&Array.isArray(value.errors)?Array.from(value.errors).flatMap(flatten):[value];
      await assert.rejects(moduleValue.exports.main(),error=>{
        const expected=[original];
        if(location==='room'&&cleanupFails)expected.push(cleanup);
        if(kind==='coercion') {
          expected.push(originalFormatting);
          if(location==='room'&&cleanupFails)expected.push(cleanupFormatting);
        }
        if(diagnosticFails)expected.push(diagnostic);
        if(location!=='room'&&cleanupFails)expected.push(...Array(serial).fill(cleanup));
        if(kind==='coercion'&&location!=='room'&&cleanupFails)expected.push(cleanupFormatting);
        const observed=flatten(error);
        const formatting=kind==='opaque'?observed.filter(value=>value!==original&&value!==cleanup&&value!==diagnostic):[];
        if(kind==='opaque') {
          assert.equal(formatting.length,cleanupFails?2:1,'each unprintable value is described only once');
          for(const reason of formatting)assert.equal(reason.name,'TypeError');
        }
        assert.deepEqual(observed.filter(value=>!formatting.includes(value)),expected,'exact operation and cleanup causes must survive diagnostics');
        if(kind==='coercion')assert.deepEqual(calls,{original:1,cleanup:cleanupFails?1:0});
        return true;
      });
      assert.deepEqual(trace,[...(location==='room'?['context']:[]),...Array.from({length:serial},(_value,index)=>'browser '+index),'server']);
    });
  }
}

// Value: diagnostic read rejection is evidence, even while null metadata preserves the report shape.
for(const mode of ['async','sync']) for(const cleanupFails of [false,true]) {
  test(`online retains ${mode} diagnostic read causes with cleanup=${cleanupFails}`,async()=>{
    const original=new Error('operation'),stateError=new Error('state read'),resourceError=new Error('resource read'),cleanup=new Error('cleanup');
    const moduleValue={exports:{}},reports=[],trace=[];
    let reads=0;
    const page={on(){},addInitScript:async()=>{},goto:async()=>{throw original;},evaluate(){
      const reason=++reads===1?stateError:resourceError;
      trace.push('read '+reads);
      if(mode==='sync')throw reason;
      return Promise.reject(reason);
    }};
    const browser={version:()=> 'fixture',newContext:async()=>({newPage:async()=>page,newCDPSession:async()=>({send:async()=>{}})}),
      close:async()=>{trace.push('browser');if(cleanupFails)throw cleanup;}};
    const server={address:()=>({port:123}),close(done){trace.push('server');done();}};
    const fakeRequire=name=>{
      if(name==='fake-playwright')return{chromium:{launch:async()=>browser}};
      if(name==='./online_host.cjs')return{createHost:async()=>({server,proxyPairs:new Set(),proxy:{}})};
      if(name==='./webrtc.cjs')return{instrument:function instrument(){}};
      return require(name);
    };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,'online.cjs'),'utf8')+'\nmodule.exports.main=main;',{
      module:moduleValue,require:fakeRequire,console:{log(){},error(value){reports.push(JSON.parse(value));}},
      process:{argv:['node','probe','/export','ws://127.0.0.1:1/v3/ws','clean'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'}},
    });
    await assert.rejects(moduleValue.exports.main(),error=>{
      assert.deepEqual(Array.from(error.errors),[original,stateError,resourceError,...(cleanupFails?[cleanup]:[])]);
      return true;
    });
    assert.deepEqual(reports[0].states,[null]);assert.deepEqual(reports[0].resources,[null]);
    assert.deepEqual(trace,['read 1','read 2','browser','server']);
  });
}

// Value: a failed resource-closure wait retains its identity through successful or rejected diagnostics and owned shutdown.
for(const diagnosticFails of [false,true]) for(const cleanupFails of [false,true]) {
  test(`resource wait preserves its cause with diagnostic=${diagnosticFails} cleanup=${cleanupFails}`,async()=>{
    const original=new Error('resource closure wait'),diagnostic=new Error('resource diagnostic');
    const contexts=[new Error('context zero'),new Error('context one')],browsers=[new Error('browser zero'),new Error('browser one')];
    const trace=[],reports=[],moduleValue={exports:{}};let launched=0;
    const engines={chromium:{async launch(){
      const index=launched++;
      const page={on(){},addInitScript:async()=>{},goto:async()=>{},waitForFunction:async operation=>{
        if(operation.name==='resourcesClosed'&&index===0)throw original;
      },evaluate:async operation=>{
        if(operation.toString().includes('result: document.body.dataset.fortressWebrtc')) {
          if(diagnosticFails&&index===0)throw diagnostic;
          return{index};
        }
        return{index};
      }};
      return{version:()=> 'fixture',newContext:async()=>({newPage:async()=>page,close:async()=>{
        trace.push('context '+index);if(cleanupFails)throw contexts[index];
      }}),close:async()=>{trace.push('browser '+index);if(cleanupFails)throw browsers[index];}};
    }}};
    const server={on(){},listen(_port,_host,ready){ready();},address:()=>({port:123}),close(done){trace.push('server');done();}};
    const fakeRequire=name=>{
      if(name==='fake-playwright')return engines;
      if(name==='node:https')return{createServer:()=>server};
      if(name==='node:fs')return{readFileSync:()=>''};
      if(name==='./webrtc_watchdog.cjs')return{boundedRoom:operation=>operation(),waitGameplay:async()=>{},waitDefaultSetup:async()=>{}};
      return require(name);
    };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,'webrtc.cjs'),'utf8')+'\nmodule.exports.main=main;',{
      module:moduleValue,require:fakeRequire,console:{log(){},error(value){reports.push(JSON.parse(value));}},setTimeout,clearTimeout,
      process:{argv:['node','probe','/export','ws://127.0.0.1:1/v3/ws','default'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'}},
    });
    const flatten=value=>value&&Array.isArray(value.errors)?Array.from(value.errors).flatMap(flatten):[value];
    await assert.rejects(moduleValue.exports.main(),error=>{
      assert.deepEqual(flatten(error),[original,...(diagnosticFails?[diagnostic]:[]),...(cleanupFails?[...contexts,...browsers]:[])]);
      return true;
    });
    assert.deepEqual(reports[0].failed_rooms[0].teardown.resources,[diagnosticFails?null:{index:0},{index:1}]);
    assert.deepEqual(trace,['context 0','context 1','browser 0','browser 1','server']);
  });
}

// Value: resetting owned storage overrides cannot replace a failed diagnostic download.
test('diagnostic export retains operation and storage-reset failures',async()=>{
  const directory=fs.mkdtempSync(path.join(require('node:os').tmpdir(),'fortress-reset-'));
  const filename=path.join(directory,'report.json');fs.writeFileSync(filename,'{}');
  try {
    for(const operationFails of [false,true])for(const cleanupFails of [false,true]) {
      const original=new Error('diagnostic download'),cleanup=new Error('storage reset');
      const native=()=>{};let stored=native;
      const context=vm.createContext({window:{fortressOnline:{state:'offline',frame:8,restores:0}},Storage:class{},IDBFactory:class{}});
      Object.defineProperty(context.Storage.prototype,'setItem',{get:()=>stored,set(value){
        if(value===native&&cleanupFails)throw cleanup;stored=value;
      }});
      context.IDBFactory.prototype.open=native;
      const page={evaluate:async operation=>vm.runInContext(`(${operation.toString()})()`,context),
        waitForEvent:()=>Promise.resolve({path:async()=>filename,suggestedFilename:()=> 'report.json'})};
      const running=collectDiagnostics([page],async()=>{if(operationFails)throw original;});
      if(operationFails||cleanupFails)await assert.rejects(running,error=>{
        if(operationFails&&cleanupFails)assert.deepEqual(Array.from(error.errors),[original,cleanup]);
        else assert.equal(error,operationFails?original:cleanup);
        return true;
      });else assert.equal((await running).length,1);
      if(!cleanupFails)assert.equal(stored,native);
    }
  } finally {fs.rmSync(directory,{recursive:true,force:true});}
});

// Value: named corrupt-control failures retain the rejected wait and any diagnostic serialization failure.
for(const stage of ['restore','desync'])for(const diagnosticFails of [false,true])for(const cleanupFails of [false,true]) {
  test(`corrupt ${stage} preserves wait causes with diagnostic=${diagnosticFails} cleanup=${cleanupFails}`,async()=>{
    const original=[new Error('wait zero'),new Error('wait one')],diagnostic=new Error('corrupt diagnostic'),cleanup=new Error('browser cleanup');
    const moduleValue={exports:{}},trace=[];let launched=0;
    const engines={chromium:{async launch(){
      const index=launched++;
      const page={on(){},addInitScript:async()=>{},goto:async()=>{},keyboard:{up:async()=>{},down:async()=>{}},
        waitForFunction:async operation=>{
          const text=operation.toString();
          if(stage==='restore'&&text.includes('restores >= 1')&&index===0)throw original[index];
          if(stage==='desync'&&text.includes('terminal_reason === 18'))throw original[index];
        },evaluate:async operation=>{
          if(diagnosticFails&&operation.toString().includes('inputs: (window.fortressOnline?.inputs'))return{toJSON(){throw diagnostic;}};
          return{room_id:'room'};
        }};
      return{version:()=> 'fixture',newContext:async()=>({newPage:async()=>page,newCDPSession:async()=>({send:async()=>{}})}),
        close:async()=>{trace.push('browser '+index);if(cleanupFails)throw cleanup;}};
    }}};
    const server={address:()=>({port:123}),close(done){trace.push('server');done();}};
    const fakeRequire=name=>{
      if(name==='fake-playwright')return engines;
      if(name==='./online_host.cjs')return{createHost:async()=>({server,proxyPairs:new Set(),proxy:{}})};
      if(name==='./webrtc.cjs')return{instrument:function instrument(){}};
      return require(name);
    };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,'online.cjs'),'utf8')+'\nmodule.exports.main=main;',{
      module:moduleValue,require:fakeRequire,console:{log(){},error(){}},
      process:{argv:['node','probe','/export','ws://127.0.0.1:1/v3/ws','corrupt'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'}},
    });
    const flatten=value=>{
      if(value&&Array.isArray(value.errors))return Array.from(value.errors).flatMap(flatten);
      return value&&value.cause!==undefined?flatten(value.cause):[value];
    };
    await assert.rejects(moduleValue.exports.main(),error=>{
      assert.deepEqual(flatten(error),[...(stage==='restore'?original.slice(0,1):original),...(diagnosticFails?[diagnostic]:[]),
        ...(cleanupFails?[cleanup,cleanup]:[])]);
      return true;
    });
    assert.deepEqual(trace,['browser 0','browser 1','server']);
  });
}

// Value: failed observer publication cannot discard the original operation or browser cleanup rejection.
for(const publicationFails of [false,true])for(const cleanupFails of [false,true]) {
  test(`spectator preserves publication=${publicationFails} cleanup=${cleanupFails} causes`,async()=>{
    const original=new Error('navigation'),publication=new Error('publication'),cleanup=new Error('browser cleanup');
    const moduleValue={exports:{}},output=[],trace=[];
    const page={on(){},addInitScript:async()=>{},goto:async()=>{throw original;}};
    const browser={newContext:async()=>({newPage:async()=>page}),close:async()=>{trace.push('browser');if(cleanupFails)throw cleanup;}};
    const fakeRequire=name=>{
      if(name==='fake-playwright')return{chromium:{launch:async()=>browser}};
      if(name==='node:fs')return{readFileSync:()=> '{}'};
      return require(name);
    };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,'spectator.cjs'),'utf8')+'\nmodule.exports.run=run;',{
      module:moduleValue,require:fakeRequire,console,setTimeout,clearTimeout,setImmediate,
      JSON:{parse:JSON.parse,stringify(value){if(publicationFails)throw publication;return JSON.stringify(value);}},
      process:{argv:['node','probe','http://fixture','runtime.json'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'},stdout:{write(value){output.push(value);}}},
    });
    await assert.rejects(moduleValue.exports.run(),error=>{
      const expected=[original,...(publicationFails?[publication]:[]),...(cleanupFails?[cleanup]:[])];
      assert.deepEqual(error&&Array.isArray(error.errors)?Array.from(error.errors):[error],expected);
      return true;
    });
    assert.equal(output.length,publicationFails?0:1);assert.deepEqual(trace,['browser']);
  });
}

// Value: event and command rejections are both observed before either can reject outside browser cleanup.
for(const mode of ['healthy','command-first','event-first']) {
  test(`diagnostic download owns both promises for ${mode}`,()=>{
    const directory=fs.mkdtempSync(path.join(require('node:os').tmpdir(),'fortress-events-'));
    const filename=path.join(directory,'report.json');fs.writeFileSync(filename,'{}');
    const program=String.raw`
const assert=require('node:assert/strict');
const {collectDiagnostics}=require(process.argv[1]);
const filename=process.argv[2],mode=process.argv[3];
const commandError=new Error('COMMAND_FAILURE'),eventError=new Error('EVENT_FAILURE');
const snapshot={state:'offline',frame:8,restores:0,storage_calls:0};
const page={evaluate:async()=>snapshot,waitForEvent:()=>mode==='healthy'?
  Promise.resolve({path:async()=>filename,suggestedFilename:()=> 'report.json'}):
  new Promise((_resolve,reject)=>setTimeout(()=>reject(eventError),mode==='command-first'?10:0))};
(async()=>{
  const command=async()=>{
    if(mode==='healthy')return;
    if(mode==='event-first')await new Promise(resolve=>setTimeout(resolve,10));
    throw commandError;
  };
  if(mode==='healthy')assert.equal((await collectDiagnostics([page],command)).length,1);
  else await assert.rejects(collectDiagnostics([page],command),error=>error===(mode==='command-first'?commandError:eventError));
  await new Promise(resolve=>setTimeout(resolve,40));
  console.log('EVENT_PAIR_OK '+mode);
})().catch(error=>{console.error(error);process.exitCode=1;});
`;
    try {
      const child=require('node:child_process').spawnSync(process.execPath,['-e',program,path.join(__dirname,'online.cjs'),filename,mode],{
        encoding:'utf8',timeout:3000,
      });
      assert.equal(child.status,0,child.stderr);assert.equal(child.stdout.trim(),'EVENT_PAIR_OK '+mode);
    } finally {fs.rmSync(directory,{recursive:true,force:true});}
  });
}

// Value: a console log disk failure outside awaited work stays fatal without escaping owned cleanup.
for(const runner of ['online','webrtc'])for(const cleanupFails of [false,true]) {
  test(`${runner} owns asynchronous console file failure with cleanup=${cleanupFails}`,async()=>{
    const disk=new Error('ENOSPC'),operation=new Error('wait stopped'),cleanup=new Error('browser cleanup');
    const moduleValue={exports:{}},trace=[];let handler,launched=0,started,release;
    const ready=new Promise(resolve=>{started=resolve;}),held=new Promise(resolve=>{release=resolve;});
    const page={on(name,value){if(name==='console')handler=value;},addInitScript:async()=>{},
      goto:async()=>{started();await held;},waitForFunction:async()=>{throw operation;},evaluate:async()=>({})};
    const engines={chromium:{async launch(){
      const index=launched++;
      return{version:()=> 'fixture',newContext:async()=>({newPage:async()=>page,newCDPSession:async()=>({send:async()=>{}}),
        close:async()=>{trace.push('context '+index);}}),close:async()=>{trace.push('browser '+index);if(cleanupFails)throw cleanup;}};
    }}};
    const server={on(){},listen(_port,_host,done){done();},address:()=>({port:123}),close(done){trace.push('server');done();}};
    const fakeRequire=name=>{
      if(name==='fake-playwright')return engines;
      if(name==='node:fs')return{readFileSync:()=>'',appendFileSync(){throw disk;}};
      if(name==='node:https')return{createServer:()=>server};
      if(name==='./online_host.cjs')return{createHost:async()=>({server,proxyPairs:new Set(),proxy:{}})};
      if(name==='./webrtc.cjs')return{instrument:function instrument(){}};
      if(name==='./webrtc_watchdog.cjs')return{boundedRoom:operation=>operation()};
      return require(name);
    };
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,runner+'.cjs'),'utf8')+'\nmodule.exports.main=main;',{
      module:moduleValue,require:fakeRequire,console:{log(){},error(){}},
      process:{argv:['node','probe','/export','ws://127.0.0.1:1/v3/ws','clean','events.log'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'}},
    });
    const running=moduleValue.exports.main();await ready;
    let escaped;
    try {handler({type:()=> 'log',text:()=> 'observed browser message'});} catch(error) {escaped=error;} finally {release();}
    await assert.rejects(running,error=>{
      assert.equal(escaped,undefined,'callback must not throw outside the operation lifetime');
      assert.equal(error.errors[0],disk);
      if(cleanupFails)assert.equal(Array.from(error.errors).filter(value=>value===cleanup).length,launched);
      return true;
    });
    assert.equal(trace.at(-1),'server');
  });
}

// Value: a native deadline interrupts held browser work while exactly one owner observes shutdown failure.
for(const mode of ['deadline','ordinary'])for(const cleanupFails of [false,true]) {
  test(`spectator native timer owns ${mode} failure with cleanup=${cleanupFails}`,()=>{
    const program=String.raw`
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const mode=process.argv[2],cleanupFails=process.argv[3]==='true';
const original=new Error('ordinary operation'),cleanup=new Error('owned cleanup'),interrupted=new Error('operation closed');
const constructed=[],trace=[],output=[],moduleValue={exports:{}};
let rejectHeld;
const page={on(){},addInitScript:async()=>{},goto(){trace.push('goto');
  return mode==='ordinary'?Promise.reject(original):new Promise((_resolve,reject)=>{rejectHeld=reject;});}};
const browser={newContext:async()=>({newPage:async()=>page}),close:async()=>{
  trace.push('close');if(cleanupFails)throw cleanup;if(rejectHeld)rejectHeld(interrupted);
}};
const fakeRequire=name=>{
  if(name==='fake-playwright')return{chromium:{launch:async()=>browser}};
  if(name==='node:fs')return{readFileSync:()=> '{}'};
  return require(name);
};
vm.runInNewContext(fs.readFileSync(process.argv[1],'utf8')+'\nmodule.exports.run=run;',{
  module:moduleValue,require:fakeRequire,console,clearTimeout,setImmediate,
  setTimeout(callback,delay){return setTimeout(callback,delay===70000?10:delay);},
  Error:function(...arguments){const value=new Error(...arguments);constructed.push(value);return value;},
  process:{argv:['node','probe','http://fixture','runtime.json'],env:{FORTRESS_PLAYWRIGHT_PACKAGE:'fake-playwright'},stdout:{write(value){output.push(value);}}},
});
const guard=setTimeout(()=>{console.error('OWNER_NOT_FINISHED');process.exitCode=2;},1000);
(async()=>{
  await assert.rejects(moduleValue.exports.run(),error=>{
    const primary=mode==='deadline'?constructed[0]:original;
    assert(primary,'deadline must have its own failure cause');
    const expected=[primary,...(cleanupFails?[cleanup]:[]),...(mode==='deadline'&&!cleanupFails?[interrupted]:[])];
    assert.deepEqual(error&&Array.isArray(error.errors)?Array.from(error.errors):[error],expected);
    return true;
  });
  clearTimeout(guard);
  assert.deepEqual(trace,['goto','close']);assert.equal(output.length,1);
  assert.equal(JSON.parse(output[0]).runnerFailurePhase,'navigation');
  await new Promise(resolve=>setTimeout(resolve,30));
  console.log('OWNED_DEADLINE_OK');
})().catch(error=>{clearTimeout(guard);console.error(error);process.exitCode=1;});
`;
    const child=require('node:child_process').spawnSync(process.execPath,['--unhandled-rejections=strict','-e',program,
      path.join(__dirname,'spectator.cjs'),mode,String(cleanupFails)],{encoding:'utf8',timeout:3000});
    assert.equal(child.status,0,child.stderr);assert.equal(child.stdout.trim(),'OWNED_DEADLINE_OK');
  });
}

// Exercise actual property assignment and ordered event dispatch at the Godot browser boundary.
function withGenerationChannel(callback, planReplacement = '') {
  class Socket {
    static OPEN = 1;
    static CLOSING = 2;
    static CLOSED = 3;
    readyState = Socket.OPEN;
    addEventListener() {}
    send() {}
  }
  class Channel {
    #message = null;
    #receiveObservers = [];
    readyState = 'open';
    observeOnly = false;
    constructor(options) { Object.assign(this, options); }
    get onmessage() { return this.#message; }
    set onmessage(value) { this.#message = value; }
    get bufferedAmount() { return 0; }
    addEventListener(name, listener) { if (name === 'message') this.#receiveObservers.push(listener); }
    send() {}
    close() { this.readyState = 'closed'; }
    dispatchEvent(event) {
      let stopped = false;
      event.stopImmediatePropagation = () => { stopped = true; };
      for (const observe of this.#receiveObservers) {
        observe(event);
        if (stopped) break;
      }
      if (!stopped && !this.observeOnly) this.#message?.call(this, event);
      return true;
    }
  }
  class Connection {
    connectionState = 'connected';
    iceConnectionState = 'connected';
    addEventListener() {}
    createDataChannel(label, options) { return new Channel({ label, ...options }); }
  }
  global.RTCDataChannel = Channel;
  global.RTCPeerConnection = Connection;
  global.WebSocket = Socket;
  global.window = { RTCPeerConnection: Connection };
  global.document = { body: { dataset: {} } };
  try {
    instrument({ count: 2, index: 1, repeatPolls: true, planReplacement });
    const socket = new window.WebSocket();
    const connection = new window.RTCPeerConnection();
    const channels = [1, 2, 3].map(id => connection.createDataChannel('link', { id }));
    const channel = channels[2];
    const packet = frame => {
      const bytes = new Uint8Array(76);
      bytes.set([70, 82, 71, 80, 3, 0, 3]);
      const layout = new DataView(bytes.buffer);
      layout.setInt32(44, frame, true);
      layout.setUint16(52, 1, true);
      return bytes.buffer;
    };
    callback({ channel, connection, channels, socket, packet });
  } finally {
    for (const name of ['window', 'document', 'WebSocket', 'RTCPeerConnection', 'RTCDataChannel']) delete global[name];
  }
}

test('each retained plan retires the previous link before acknowledgment', () => {
  withGenerationChannel(({ connection, channels }) => {
    assert.equal(window.fortressArmGeneration(), true);
    assert.equal(window.fortressObservePlanStage(1), true);
    let previous = { connection, channels };
    for (const stage of [2, 3]) {
      const replacement = new window.RTCPeerConnection();
      const links = [1, 2, 3].map(id => replacement.createDataChannel('link', { id }));
      assert.equal(window.fortressObservePlanStage(stage), false);
      if (stage === 2) previous.connection.connectionState = 'closed';
      else for (const channel of previous.channels) channel.close();
      assert.equal(window.fortressObservePlanStage(stage), false);
      previous.connection.connectionState = 'closed';
      for (const channel of previous.channels) channel.close();
      for (const channel of links) channel.readyState = 'connecting';
      assert.equal(window.fortressObservePlanStage(stage), true);
      previous = { connection: replacement, channels: links };
    }
  }, 'roundtrip');
});

test('generation witness refuses a live replay seen only by the browser observer', () => {
  withGenerationChannel(({ channel, packet }) => {
    let entries = 0;
    channel.onmessage = () => { entries++; };
    channel.dispatchEvent({ data: packet(0), isTrusted: true });
    assert.equal(entries, 0);
    channel.observeOnly = true;
    assert.equal(window.fortressReleaseLiveInput(), false);
    assert.equal(entries, 0);
  });
});

test('generation witness refuses an open auxiliary socket after the original socket closes', () => {
  withGenerationChannel(({ socket, connection, channels }) => {
    const armed = window.fortressArmGeneration?.();
    const auxiliary = new window.WebSocket();
    connection.connectionState = 'closed';
    for (const channel of channels) channel.close();
    socket.readyState = WebSocket.CLOSING;
    assert.equal(auxiliary.readyState, WebSocket.OPEN);
    assert.equal(window.fortressGenerationChannelsClosed(), false);
    assert.equal(armed, true);
  });
});

test('generation witness requires the captured Godot callback to detach before native close', () => {
  for (const detachBeforeClose of [true, false]) {
    withGenerationChannel(({ channel, connection, channels, packet }) => {
      const entries = [];
      channel.onmessage = event => entries.push(event.data);
      channel.dispatchEvent({ data: packet(0), isTrusted: true });
      assert.equal(window.fortressReleaseLiveInput(), true);
      assert.equal(entries.length, 1);
      assert.equal(window.fortressRtc.lateInput.liveHandler, window.fortressRtc.lateInput.original);
      assert.equal(window.fortressArmGeneration(), true);
      channel.dispatchEvent({ data: packet(40), isTrusted: true });
      assert.equal(entries.length, 1);
      connection.connectionState = 'closed';
      if (detachBeforeClose) {
        channel.onmessage = null;
        channel.readyState = 'closing';
      }
      for (const link of channels) link.close();
      if (!detachBeforeClose) channel.onmessage = null;
      assert.equal(window.fortressReleaseRetiredInput(), detachBeforeClose);
      assert.equal(window.fortressRtc.generationInput.handlerFence, detachBeforeClose);
      assert.equal(entries.length, 1);
    });
  }
});

test('generation witness preserves the live handler identity and first close receipt', async t => {
  for (const defect of ['replacement handler', 'second close', 'already closed', 'closing before detachment']) {
    await t.test(defect, () => withGenerationChannel(({ channel, connection, channels, packet }) => {
      channel.onmessage = () => {};
      channel.dispatchEvent({ data: packet(0), isTrusted: true });
      assert.equal(window.fortressReleaseLiveInput(), true);
      assert.equal(window.fortressArmGeneration(), true);
      if (defect === 'replacement handler') channel.onmessage = () => {};
      channel.dispatchEvent({ data: packet(40), isTrusted: true });
      connection.connectionState = 'closed';
      if (defect === 'second close') channel.close();
      if (defect === 'already closed') channel.readyState = 'closed';
      if (defect === 'closing before detachment') channel.readyState = 'closing';
      channel.onmessage = null;
      for (const link of channels) link.close();
      assert.equal(window.fortressReleaseRetiredInput(), false, defect);
      assert.equal(window.fortressRtc.generationInput.handlerFence, false, defect);
    }));
  }
});

// Value: protects=terminal relay receipts keep partial samples and live proxy ownership; fails_when=a wait rejects before the success return;
// why_new=the successful physical witness never enters this failure path; seam=physical controller and proxy snapshot.
test('a failed hold keeps completed samples and current proxy state', async () => {
  const terminal = new Error('endpoint disconnected while holding the original carrier');
  const pages = Array.from({ length: 2 }, () => ({
    evaluate: async () => ({ session: 'frozen-session' }),
    waitForFunction: async (_, key) => {
      if (key === 'Held') throw terminal;
      return { jsonValue: async () => true, dispose: async () => {} };
    },
  }));
  const trigger = { carrier: 'abcd', envelope: 'bc', chunk: '0123' };
  let forwarding = 2;
  const sockets = new Map([
    [0, { arm() {}, observed: () => true, snapshot: () => ({ forwarding, paused: true, trigger }) }],
    [1, { snapshot: () => ({ forwarding: 0, paused: false }) }],
  ]);
  const receipt = createPhysicalReceipt(true);
  receipt.uuids = ['recipient', 'sender'];

  await assert.rejects(runPhysical(pages, sockets, receipt), error => error === terminal);
  forwarding += 3;
  const failure = capturePhysicalFailure(sockets, receipt);

  assert.equal(failure.phase, 'await_held_endpoints');
  assert.equal(failure.samples.length, 16);
  assert.equal(failure.samples[0].sockets[0].forwarding, 2);
  assert.deepEqual(failure.trigger, trigger);
  assert.deepEqual(failure.proxies.map(({ page, forwarding, paused }) => ({ page, forwarding, paused })),
    [{ page: 0, forwarding: 5, paused: true }, { page: 1, forwarding: 0, paused: false }]);
  receipt.samples[0].sockets[0].forwarding = 0;
  assert.equal(failure.samples[0].sockets[0].forwarding, 2);
});

// Value: an initial relay selection cannot hide the first fallback after direct gameplay.
test('wide mesh keeps first activations and orders the fault even at equal clock readings', () => {
  const channel = { id: 3, readyState: 'open', addEventListener(_name, deliver) { this.deliver = deliver; } };
  class Connection {
    createDataChannel() { return channel; }
  }
  const sandbox = vm.createContext({
    window: { WebSocket: class {} }, RTCPeerConnection: Connection, ArrayBuffer,
    performance: { now: () => 1, timeOrigin: 1000 },
  });
  vm.runInContext(`(${instrumentWideMesh.toString()})(8, false, false, true)`, sandbox);
  const probe = sandbox.window.fortressWideMesh;
  const record = (slot, trigger, transport_us) => probe.recordRelayActivation({ local_slot: 2, remote_slot: slot, trigger, transport_us });
  new Connection().createDataChannel();
  record(3, 'no_direct_route', 98);
  const gameplay = new Uint8Array(58);
  gameplay.set([3, 0], 6);
  gameplay.set([1, 3, 8], 54);
  channel.deliver({ data: gameplay.buffer, isTrusted: true });
  probe.original = channel;
  probe.recordFault(2, 3, 'close');
  channel.readyState = 'closed';
  record(3, 'send_unavailable', 100);
  record(3, 'receive_silence', 101);
  record(2, 'send_unavailable', 102);
  record(8, 'send_unavailable', 102);
  record(7, 'receive_silence', 103);
  const trace = JSON.parse(JSON.stringify(probe.routeTrace()));
  assert.deepEqual(trace, {
    time_origin_ms: 1000,
    first_activations: [
      { local_slot: 2, remote_slot: 3, trigger: 'no_direct_route', transport_us: 98, page_us: 1000, order: 1 },
      { local_slot: 2, remote_slot: 7, trigger: 'receive_silence', transport_us: 103, page_us: 1000, order: 4 },
    ],
    first_after_direct: [
      { local_slot: 2, remote_slot: 3, trigger: 'send_unavailable', transport_us: 100, page_us: 1000, order: 3,
        last_gameplay_channel: { id: 1, state: 'closed' } },
    ],
    fault: { local_slot: 2, remote_slot: 3, action: 'close', page_us: 1000, order: 2, channel: { id: 1, state: 'open' } },
  });
});

// Value: protects=the post-release direct restoration wait and room deadline; fails_when=the wait
// omits recovery attempts, retry gaps or restore grace, or the wrapper stops using the room deadline;
// why_new=Nightly 51499928931 held replacement signaling past the first 30 s SDK attempt and the old
// 30 s post-release wait expired while slot 6 was still on relay; seam=live wide-mesh wait budget
test('wide mesh post-release wait covers every large-room recovery attempt', async () => {
  const cases = [
    { pages: 8, minimum: 3 * (30000 + 500) + 1000, expected: WIDE_MESH_RECOVERY.release_wait_ms },
    { pages: 4, minimum: 30000, expected: WIDE_MESH_RECOVERY.four_seat_wait_ms },
  ];
  for (const { pages: count, minimum, expected } of cases) {
    const sentinel = new Error('captured final wide-mesh wait');
    let capturedTimeout = null;
    const pages = Array.from({ length: count }, (_, index) => ({
      index,
      keyboard: { down() {}, up() {} },
      async evaluate(operation) {
        const source = operation.toString();
        if (source.includes('selected peer must still be predicting')) {
          return { index: 0, missing: 2, predicted: 4, wire: '', confirmed: 2, restores: 0 };
        }
        if (source.includes('function phaseInputs')) return Array.from({ length: 12 }, () => 0);
        if (source.includes('window.fortressWideMesh.sample()')) {
          return {
            slot: index, uuid: `player-${index}`, confirmed: 10, frame: 10,
            mesh_observation: { relay_peers: [], predicted_inputs: {} },
          };
        }
        if (source.includes('window.fortressOnline.room')) return 'room';
        if (source.includes('window.fortressOnline.slot')) return index;
        return undefined;
      },
    }));
    const wait = (page, expression, timeout) => {
      const source = expression.toString();
      if (source.includes('expected.count - 1') && source.includes('mesh_observation.relay_peers.length === 0')
          && source.includes('expected.confirmed')) {
        capturedTimeout = timeout;
        return Promise.reject(sentinel);
      }
      return Promise.resolve(true);
    };
    await assert.rejects(runWideMeshForTest({
      pages, socketEndpoint: 'ws://127.0.0.1:1/v3/ws', command: async () => {},
      wait, resourceCounts: () => ({}), silent: false, receiver: 0, exactRepair: false,
    }), error => error === sentinel);
    assert.equal(capturedTimeout, expected);
    assert.ok(capturedTimeout >= minimum,
      'post-release wait covers the replacement attempts, retry gaps and restore grace');
  }
  const modulePath = require.resolve('./online_wide_mesh.cjs');
  const watchdogPath = require.resolve('./webrtc_watchdog.cjs');
  const cachedModule = require.cache[modulePath];
  const cachedWatchdog = require.cache[watchdogPath];
  const deadline = new Error('captured bounded room deadline');
  let captured = null;
  require.cache[watchdogPath] = { id: watchdogPath, filename: watchdogPath, loaded: true, exports: {
    boundedRoom(operation, timeout, label) { captured = { timeout, label }; return Promise.reject(deadline); },
  } };
  delete require.cache[modulePath];
  try {
    const wrapped = require('./online_wide_mesh.cjs');
    await assert.rejects(wrapped.runWideMesh({}), error => error === deadline);
    assert.equal(captured.timeout, wrapped.WIDE_MESH_RECOVERY.room_timeout_ms);
    assert.ok(captured.timeout >= wrapped.WIDE_MESH_RECOVERY.release_wait_ms + 60000,
      'absolute room deadline covers the large-room recovery wait plus setup headroom');
  } finally {
    require.cache[modulePath] = cachedModule;
    require.cache[watchdogPath] = cachedWatchdog;
  }
});
