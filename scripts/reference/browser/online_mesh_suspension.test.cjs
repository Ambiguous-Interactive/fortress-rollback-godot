// Value: protects=the suspension wait from a fixed 4 s assumption; fails_when=gaps are ignored, the cap is exceeded, or no relay confirmation is accepted; seam=bound and probe.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const {
  SUSPENSION_WAIT_CAP_MS, observeMeshSuspension, retainedCheckpointAtOrAfter, suspensionWaitMs,
  waitForConfirmedRestoredRoute, waitForInputFrontier,
} = require('./online_mesh_suspension.cjs');

const gap = value => ({ confirmation_max_gap_us: value });
const before = [
  { slot: 0, uuid: '00000000-0000-0000-0000-000000000000', confirmed: 40, scheduling: gap(1_000_000) },
  { slot: 1, uuid: '11111111-1111-1111-1111-111111111111', confirmed: 40, scheduling: gap(1_000_000) },
  { slot: 2, uuid: '22222222-2222-2222-2222-222222222222', confirmed: 40, scheduling: gap(2_500_000) },
  { slot: 3, uuid: '33333333-3333-3333-3333-333333333333', confirmed: 40, scheduling: gap(1_000_000) },
];

function fakePage(index, { reject = false } = {}) {
  const calls = { index, waits: [], predicates: [], arm: null };
  return {
    calls,
    async evaluate(run, argument) {
      if (run.name === 'armMeshSuspension') {
        calls.arm = argument;
        return undefined;
      }
      if (run.name === 'duringInputs') return Array.from({ length: 64 }, () => 0);
      return index;
    },
    async waitForFunction(_run, cut, options) {
      calls.waits.push({ cut, options });
      if (reject) {
        const error = new Error('wait timed out');
        error.name = 'TimeoutError';
        throw error;
      }
      return {
        jsonValue: async () => JSON.stringify({ slot: index, confirmed: cut + 1,
          mesh_observation: { relay_peers: [] }, host_now_us: 1000 + index }),
        dispose: async () => {},
      };
    },
  };
}

async function fakeWait(page, expression, _timeout, expected) {
  const identity = { room: 'room', room_id: 'room-id', game_lifetime: 1, session_id: 'session' };
  const history = Array.from({ length: 64 + page.calls.index }, () => page.calls.index);
  const accepted = { slot: page.calls.index, confirmed: 50, ...identity, mesh_observation: { relay_peers: [] } };
  const later = { slot: page.calls.index, mesh_observation: { relay_peers: ['later'] } };
  global.window = {
    fortressOnline: { state: 'playing', confirmed: expected.frontier, snapshot_ceiling: 100,
      host_now_us: expected.hostTime, ...identity, inputs: history, mesh_observation: { relay_peers: expected.relay } },
    fortressWideMesh: {
      sample: () => accepted,
      suspension: {
        open: () => [0, 1, 2],
        after: () => ({
          direct: Object.fromEntries(expected.direct.map(slot => [slot, {}])),
          relay: Object.fromEntries(expected.relay.map(uuid => [uuid.replaceAll('-', ''), {}])),
        }),
        freezeAfter: () => {},
      },
    },
  };
  page.calls.predicates.push({ expression: expression.name, expected });
  const sample = expression(expected);
  global.window.fortressWideMesh.sample = () => later;
  return { jsonValue: async () => sample, dispose: async () => {} };
}

async function observe({ silent = false, overrides = {} } = {}) {
  const pages = before.map((_, index) => fakePage(index, overrides[index]));
  const result = await observeMeshSuspension({
    pages,
    before,
    wait: fakeWait,
    suspend: async () => ({ label: 'wide-mesh-star', peers: [{ frame_before: 44, gap_us: 2_222_900 }] }),
    silent,
    inputBoundary: 40,
  });
  return { pages, result };
}

test('the bound covers every required confirmation at the measured pause and page gaps', () => {
  assert.equal(retainedCheckpointAtOrAfter(255), 255);
  assert.equal(retainedCheckpointAtOrAfter(256), 256);
  assert.equal(retainedCheckpointAtOrAfter(257), 272);
  assert.equal(retainedCheckpointAtOrAfter(304), 304);
  assert.equal(retainedCheckpointAtOrAfter(318), 320);
  const cases = [
    { observation: { suspensionGapUs: 2_100_000 }, expected: 12_600 },
    { observation: { confirmationGapUs: 2_991_120 }, expected: 17_947 },
    { observation: { suspensionGapUs: 2_100_000, confirmationGapUs: 1_600_000 }, expected: 22_200 },
    { observation: { confirmationGapUs: 100_000 }, expected: 4000 },
    { observation: { confirmationGapUs: 10_000_000 }, expected: SUSPENSION_WAIT_CAP_MS },
    { observation: {}, expected: 4000 },
    { observation: { suspensionGapUs: -1, confirmationGapUs: -1 }, expected: 4000 },
  ];
  for (const { observation, expected } of cases)
    assert.equal(suspensionWaitMs(observation), expected, JSON.stringify(observation));
});

test('the witness waits on the slowest measured page and returns every relay sample', async () => {
  const { pages, result } = await observe();
  const expected = 28_338;
  for (const page of pages) assert.deepEqual(page.calls.waits.map(wait => wait.options.timeout), [expected]);
  assert.equal(pages[0].calls.waits[0].cut, 44);
  assert.equal(result.during.length, 4);
  assert.deepEqual(result.during.map(peer => peer.slot), [0, 1, 2, 3]);
  assert.equal(result.restored[3], 3);
  assert.deepEqual(result.confirmation_wait, { timeout_ms: expected, suspension_gap_us: 2_222_900,
    pages: before.map(peer => ({ confirmed: 40, confirmationGapUs: peer.scheduling.confirmation_max_gap_us })) });
});

test('the accepting predicate returns the route it froze, not a later live route', () => {
  const accepted = { slot: 0, mesh_observation: { relay_peers: [] } };
  const later = { slot: 0, mesh_observation: { relay_peers: ['later'] } };
  let live = accepted;
  let freezeCalls = 0;
  let sampleCalls = 0;
  global.window = {
    fortressOnline: { state: 'playing', confirmed: 50, snapshot_ceiling: 100, host_now_us: 2000,
      mesh_observation: { relay_peers: [] } },
    fortressWideMesh: {
      sample: () => { sampleCalls += 1; return live; },
      suspension: { after: () => ({ direct: { 1: {} }, relay: {} }), freezeAfter: () => { freezeCalls += 1; } },
    },
  };
  const expected = { frontier: 50, checkpoint: 10, relay: [], hostTime: 0, direct: [1] };
  const result = waitForConfirmedRestoredRoute(expected);
  assert.equal(result, accepted);
  assert.equal(freezeCalls, 1, 'the accepting predicate freezes the input receipts');
  assert.equal(sampleCalls, 1, 'the predicate samples the accepted route once');
  live = later;
  assert.equal(result, accepted, 'a later live route must not replace the accepted sample');
  assert.equal(waitForConfirmedRestoredRoute({ ...expected, frontier: 51 }), null,
    'a not-ready predicate must not return a route');
  delete global.window;
});

test('the witness returns the accepted route after the live route changes', async () => {
  const { result } = await observe();
  assert.deepEqual(result.after.map(sample => sample.mesh_observation.relay_peers), [[], [], [], []],
    'the witness must not read the later live route');
});

test('the room waits for every page input history to cover the accepted frontier', async () => {
  const { pages, result } = await observe();
  const frontier = Math.max(...result.after.map(sample => sample.confirmed));
  const identity = { room: 'room', room_id: 'room-id', game_lifetime: 1, session_id: 'session' };
  for (const page of pages) {
    const last = page.calls.predicates.at(-1);
    assert.equal(last.expression, 'waitForInputFrontier');
    assert.deepEqual(last.expected, { frontier, ...identity });
  }
  for (const [index, sample] of result.after.entries()) {
    assert.ok(sample.inputs.length > sample.confirmed, 'the accepted sample binds the covering history');
    assert.equal(sample.inputs[0], index, 'each sample binds its own page history');
  }
  global.window = { fortressOnline: { state: 'playing', ...identity, inputs: Array.from({ length: frontier }, () => 0) } };
  assert.equal(waitForInputFrontier({ frontier, ...identity }), null, 'a history at the accepted frontier cannot cover it');
  global.window.fortressOnline.inputs.push(0);
  assert.equal(waitForInputFrontier({ frontier, ...identity }).length, frontier + 1, 'a history beyond the accepted frontier covers it');
  global.window.fortressOnline.session_id = 'other';
  assert.equal(waitForInputFrontier({ frontier, ...identity }), null, 'a new session is not the accepted room');
  delete global.window;
});

test('a frontier beyond the retained history is rejected before the wait', async () => {
  const identity = { room: 'room', room_id: 'room-id', game_lifetime: 1, session_id: 'session' };
  const pages = before.map((_, index) => fakePage(index));
  const wait = async page => ({
    jsonValue: async () => ({ slot: page.calls.index, confirmed: 8192, ...identity, mesh_observation: { relay_peers: [] } }),
    dispose: async () => {},
  });
  const failure = await observeMeshSuspension({
    pages, before, wait,
    suspend: async () => ({ label: 'wide-mesh-star', peers: [{ frame_before: 44, gap_us: 2_222_900 }] }),
    silent: false, inputBoundary: 40,
  }).then(() => null, error => error);
  assert.ok(failure, 'the witness must reject an uncovered frontier');
  assert.match(failure.message, /accepted frontier exceeds the retained input history/);
  assert.match(failure.message, /"frontier":8192/);
});

test('the silent role arms the first page with its partner slot', async () => {
  const { pages } = await observe({ silent: true });
  assert.equal(pages[0].calls.arm.postFenceSnapshots, 4);
  assert.equal(pages[0].calls.arm.silentSlot, before[1].slot);
  assert.deepEqual(pages[0].calls.arm.affected.map(peer => peer.slot), [1, 2, 3]);
  assert.equal(pages[1].calls.arm.silentSlot, -1);
});

test('a room that never confirms relay gameplay still fails at the measured bound', async () => {
  const pages = before.map((_, index) => fakePage(index, { reject: true }));
  const failure = await observeMeshSuspension({
    pages,
    before,
    wait: fakeWait,
    suspend: async () => ({ label: 'wide-mesh-star', peers: [{ frame_before: 44, gap_us: 2_222_900 }] }),
    silent: false,
    inputBoundary: 40,
  }).then(() => null, error => error);
  assert.ok(failure, 'the witness must reject instead of returning an unchecked room');
  assert.match(failure.message, /did not confirm original gameplay/);
  assert.match(failure.message, /"timeout_ms":28338/);
  assert.match(failure.message, /"suspension_gap_us":2222900/);
});
