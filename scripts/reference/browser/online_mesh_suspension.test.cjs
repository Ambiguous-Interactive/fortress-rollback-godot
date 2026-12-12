// Value: protects=the suspension wait from a fixed 4 s assumption; fails_when=gaps are ignored, the cap is exceeded, or no relay confirmation is accepted; seam=bound and probe.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const {
  installRouteCapture, SUSPENSION_WAIT_CAP_MS, observeMeshSuspension, suspensionWaitMs,
} = require('./online_mesh_suspension.cjs');

const gap = value => ({ confirmation_max_gap_us: value });
const before = [
  { slot: 0, uuid: '00000000-0000-0000-0000-000000000000', confirmed: 40, scheduling: gap(1_000_000) },
  { slot: 1, uuid: '11111111-1111-1111-1111-111111111111', confirmed: 40, scheduling: gap(1_000_000) },
  { slot: 2, uuid: '22222222-2222-2222-2222-222222222222', confirmed: 40, scheduling: gap(2_500_000) },
  { slot: 3, uuid: '33333333-3333-3333-3333-333333333333', confirmed: 40, scheduling: gap(1_000_000) },
];

function fakePage(index, { reject = false } = {}) {
  const calls = { waits: [], arm: null, evaluates: [], sample: null };
  return {
    calls,
    async evaluate(run, argument) {
      calls.evaluates.push(run.name);
      if (run.name === 'installRouteCapture') {
        global.window = {};
        run();
        calls.capture = global.window.fortressRouteCapture;
        return undefined;
      }
      if (run.name === 'armMeshSuspension') {
        calls.arm = argument;
        return undefined;
      }
      if (run.name === 'sampleAfter') {
        global.window = { fortressRouteCapture: calls.capture };
        const capture = calls.capture;
        const frozen = { slot: index, mesh_observation: { relay_peers: [] } };
        capture.freeze(() => frozen);
        const live = { slot: index, mesh_observation: { relay_peers: ['later'] } };
        global.window.fortressWideMesh = { sample: () => live, suspension: { sampleAfter: () => capture.read() } };
        calls.sample = run();
        return calls.sample;
      }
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

async function observe({ silent = false, overrides = {} } = {}) {
  const pages = before.map((_, index) => fakePage(index, overrides[index]));
  const result = await observeMeshSuspension({
    pages,
    before,
    wait: async () => {},
    suspend: async () => ({ label: 'wide-mesh-star', peers: [{ frame_before: 44, gap_us: 2_222_900 }] }),
    silent,
    inputBoundary: 40,
  });
  return { pages, result };
}

test('the bound covers every required confirmation at the measured pause and page gaps', () => {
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

test('the capture returns the accepted route after a later live change', () => {
  global.window = {};
  installRouteCapture();
  const capture = global.window.fortressRouteCapture;
  assert.throws(() => capture.read(), /suspension route sample is missing/);
  const accepted = { route: 'direct' };
  assert.deepEqual(capture.freeze(() => accepted), accepted);
  const live = { route: 'relay' };
  assert.deepEqual(capture.read(), accepted, 'a later live route must not replace the accepted one');
  capture.reset();
  assert.throws(() => capture.read(), /suspension route sample is missing/);
  assert.deepEqual(capture.freeze(() => live), live, 'a reset capture takes the new accepted route');
  delete global.window;
});

test('the final route sample is captured with the wait that accepted it', async () => {
  const { pages, result } = await observe();
  assert.ok(pages.every(page => page.calls.evaluates.includes('sampleAfter')),
    'the after sample must come from the freeze captured in the final wait');
  for (const [index, page] of pages.entries()) {
    const captured = { slot: index, mesh_observation: { relay_peers: [] } };
    assert.deepEqual(page.calls.sample, captured, 'the witness must read the captured route');
    assert.deepEqual(result.after[index], captured);
    assert.notDeepEqual(result.after[index], { slot: index, mesh_observation: { relay_peers: ['later'] } },
      'a later live route must not replace the captured route');
  }
});

test('the silent role arms the first page with its partner slot', async () => {
  const { pages } = await observe({ silent: true });
  assert.equal(pages[0].calls.arm.silentSlot, before[1].slot);
  assert.deepEqual(pages[0].calls.arm.affected.map(peer => peer.slot), [1, 2, 3]);
  assert.equal(pages[1].calls.arm.silentSlot, -1);
});

test('a room that never confirms relay gameplay still fails at the measured bound', async () => {
  const pages = before.map((_, index) => fakePage(index, { reject: true }));
  const failure = await observeMeshSuspension({
    pages,
    before,
    wait: async () => {},
    suspend: async () => ({ label: 'wide-mesh-star', peers: [{ frame_before: 44, gap_us: 2_222_900 }] }),
    silent: false,
    inputBoundary: 40,
  }).then(() => null, error => error);
  assert.ok(failure, 'the witness must reject instead of returning an unchecked room');
  assert.match(failure.message, /did not confirm original gameplay/);
  assert.match(failure.message, /"timeout_ms":28338/);
  assert.match(failure.message, /"suspension_gap_us":2222900/);
});
