// Value: protects=the suspension wait from a fixed 4 s assumption; fails_when=gaps are ignored, the cap is exceeded, or no relay confirmation is accepted; seam=exported bound.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const {
  SUSPENSION_CONFIRMATIONS, SUSPENSION_WAIT_CAP_MS, observeMeshSuspension, suspensionWaitMs,
} = require('./online_mesh_suspension.cjs');

const gap = value => ({ confirmation_max_gap_us: value });
const before = [
  { slot: 0, uuid: '00000000-0000-0000-0000-000000000000', confirmed: 22, scheduling: gap(1_000_000) },
  { slot: 1, uuid: '11111111-1111-1111-1111-111111111111', confirmed: 22, scheduling: gap(1_000_000) },
  { slot: 2, uuid: '22222222-2222-2222-2222-222222222222', confirmed: 22, scheduling: gap(2_500_000) },
  { slot: 3, uuid: '33333333-3333-3333-3333-333333333333', confirmed: 22, scheduling: gap(1_000_000) },
];

function fakePage(index, { reject = false } = {}) {
  const calls = { waits: [] };
  return {
    calls,
    async evaluate(run) {
      if (run.name === 'armMeshSuspension') return undefined;
      return index;
    },
    async waitForFunction(_run, cut, options) {
      calls.waits.push({ cut, options });
      if (reject) throw new Error('wait timed out');
      return {
        jsonValue: async () => JSON.stringify({ slot: index, confirmed: cut + SUSPENSION_CONFIRMATIONS,
          mesh_observation: { relay_peers: [] }, host_now_us: 1000 + index }),
        dispose: async () => {},
      };
    },
  };
}

async function observe(overrides = {}) {
  const pages = before.map((_, index) => fakePage(index, overrides[index]));
  const result = await observeMeshSuspension({
    pages,
    before,
    wait: async () => {},
    suspend: async () => ({ label: 'wide-mesh-star', peers: [{ frame_before: 44, gap_us: 2_222_900 }] }),
    silent: false,
    inputBoundary: 40,
  });
  return { pages, result };
}

test('the bound covers four measured gaps', () => {
  const cases = [
    { observation: { suspensionGapUs: 2_100_000 }, expected: 8400 },
    { observation: { confirmationGapUs: 2_991_120 }, expected: 11_965 },
    { observation: { suspensionGapUs: 2_222_900, confirmationGapUs: 1_000_000 }, expected: 8892 },
    { observation: { confirmationGapUs: 100_000 }, expected: 4000 },
    { observation: { confirmationGapUs: 10_000_000 }, expected: SUSPENSION_WAIT_CAP_MS },
    { observation: {}, expected: 4000 },
    { observation: { suspensionGapUs: -1, confirmationGapUs: -1 }, expected: 4000 },
  ];
  for (const { observation, expected } of cases)
    assert.equal(suspensionWaitMs(observation), expected, JSON.stringify(observation));
});

test('the witness waits on the slowest measured gap and returns every relay sample', async () => {
  const { pages, result } = await observe();
  const expected = 10_000;
  for (const page of pages) assert.deepEqual(page.calls.waits.map(wait => wait.options.timeout), [expected]);
  assert.equal(pages[0].calls.waits[0].cut, 44);
  assert.equal(result.during.length, 4);
  assert.deepEqual(result.during.map(peer => peer.slot), [0, 1, 2, 3]);
  assert.equal(result.restored[3], 3);
  assert.deepEqual(result.confirmation_wait, { timeout_ms: expected, suspension_gap_us: 2_222_900,
    pages: before.map(peer => ({ confirmed: 22, confirmationGapUs: peer.scheduling.confirmation_max_gap_us })) });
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
  assert.match(failure.message, /"timeout_ms":10000/);
  assert.match(failure.message, /"suspension_gap_us":2222900/);
});
