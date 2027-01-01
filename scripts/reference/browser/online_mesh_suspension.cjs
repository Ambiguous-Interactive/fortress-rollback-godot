// A post-pause confirmation waits at most one suspension gap plus one page gap; budget six intervals.
const SUSPENSION_CONFIRMATIONS = 6;
// The Python validator requires up to four retained canonical checkpoints after the pause
// fence. The sample gate must not demand more confirmations than that proof can cover.
const SUSPENSION_POST_FENCE_SNAPSHOTS = 4;
// The wide observer retains frames 0 through 8191 for the canonical comparison.
const INPUT_HISTORY_CAPACITY = 8192;
// A fast room needs no calibration; a slow room may need the time described by its measured gaps.
const SUSPENSION_WAIT_FLOOR_MS = 4000;
// Keep the wait inside the enclosing room watchdog while still covering the measured gaps.
const SUSPENSION_WAIT_CAP_MS = 30000;

// Mirror online_bridge.gd snapshot retention: dense below 256, then every 16 frames.
function retainedCheckpointAtOrAfter(frame) {
  return frame < 256 ? frame : Math.ceil(frame / 16) * 16;
}

// Value: protects the relay-confirmation wait from a fixed wall-clock assumption; fails_when
// the bound ignores the page's measured confirmation gap or the suspension's own gap.
// A confirmation after the pause waits at most the pause plus the page's pre-pause gap; one
// such interval per required confirmation is the measured upper bound for the wait.
function suspensionWaitMs({ suspensionGapUs = 0, confirmationGapUs = 0 } = {}) {
  const pauseUs = Number.isSafeInteger(suspensionGapUs) && suspensionGapUs > 0 ? suspensionGapUs : 0;
  const pageUs = Number.isSafeInteger(confirmationGapUs) && confirmationGapUs > 0 ? confirmationGapUs : 0;
  return Math.min(SUSPENSION_WAIT_CAP_MS,
    Math.max(SUSPENSION_WAIT_FLOOR_MS, Math.ceil(SUSPENSION_CONFIRMATIONS * (pauseUs + pageUs) / 1000)));
}

// Value: protects=the canonical input history from lagging an accepted route; fails_when=the
// room pauses before every page retained the confirmation the route accepted. Returns the
// retained history so the accepted sample can use it as the canonical source.
function waitForInputFrontier(expected) {
  const state = window.fortressOnline;
  const sameRoom = state.state === 'playing' && state.room === expected.room
    && state.room_id === expected.room_id && state.game_lifetime === expected.game_lifetime
    && state.session_id === expected.session_id;
  return sameRoom && state.inputs.length > expected.frontier ? state.inputs : null;
}

// Value: binds the accepted route to the wait that accepts it; fails_when=a later
// silence watch can replace the sample after the accepting predicate runs.
function waitForConfirmedRestoredRoute(expected) {
  const state = window.fortressOnline;
  const active = state.mesh_observation.relay_peers;
  const { direct, relay } = window.fortressWideMesh.suspension.after();
  const ready = state.state === 'playing' && state.confirmed >= expected.frontier
    && state.snapshot_ceiling >= expected.checkpoint
    && state.host_now_us >= expected.hostTime
    && active.length === expected.relay.length && expected.relay.every(uuid => active.includes(uuid))
    && expected.direct.every(slot => slot in direct)
    && expected.relay.every(uuid => relay[uuid.replaceAll('-', '')]);
  if (!ready) return null;
  window.fortressWideMesh.suspension.freezeAfter();
  return window.fortressWideMesh.sample();
}

function armMeshSuspension({ roster, affected, requiredRelay, silentSlot, postFenceSnapshots }) {
  const probe = window.fortressWideMesh;
  const relay = window.fortressRelayReconnect;
  const checkpointAtOrAfter = frame => frame < 256 ? frame : Math.ceil(frame / 16) * 16;
  const originals = Object.fromEntries(roster.map(({ slot }) => [slot, probe.channels[slot]]));
  if (Object.values(originals).some(channel => channel?.readyState !== 'open' || channel.ordered || channel.maxPacketLifeTime !== 1))
    throw new Error('original unreliable channels must be open before suspension');
  const open = () => Object.keys(originals).filter(slot => originals[slot].readyState === 'open').map(Number);
  probe.silentChannel = originals[silentSlot];
  probe.direct = {};
  relay.bySender = {};
  const peers = new Map(affected.map(peer => [originals[peer.slot], peer]));
  const healthy = roster.filter(peer => !affected.some(link => link.slot === peer.slot));
  const controls = Object.fromEntries(affected.map(({ slot }) => [slot, []]));
  const transitions = Object.fromEntries(affected.map(({ slot }) => [slot, []]));
  let predictionPeak = 0;
  let serviceGapPeak = 0;
  let publication = window.fortressOnline;
  let order = 0;
  const stamp = () => ({ order: ++order, at_us: Math.floor(performance.now() * 1000) });
  let samples = [];
  let lastSample = null;
  let why = { };
  let fence = -1;
  let frozenAfter = null;
  const relayInputs = new Map();
  const directInputs = new Map();
  const retain = (inventory, key, row, first, last) => {
    const recent = inventory.get(key) ?? [];
    if (recent.at(-1)?.row !== row) recent.push({ row, first, last });
    if (recent.length > 16) recent.shift();
    inventory.set(key, recent);
  };
  relay.observeInput = (row, start, end) => retain(relayInputs, row.from, row, start, end - 1);
  probe.observeInput = (slot, wire, start, end) => retain(directInputs, String(slot), wire, start, end - 1);
  const inputEvidence = (inventory, snapshotFrame) => {
    const receipts = {};
    const used = {};
    for (const [key, recent] of inventory) {
      const packet = recent.findLast(({ first, last }) => first < snapshotFrame && last > fence);
      if (!packet) continue;
      receipts[key] = packet.row;
      used[key] = Math.min(snapshotFrame - 1, packet.last);
    }
    return { receipts, used };
  };
  const lastSnapshot = () => Math.max(-1, ...Object.keys(publication.snapshots).map(Number));
  Object.defineProperty(window, 'fortressOnline', {
    configurable: true,
    get: () => publication,
    set: value => {
      if (value.state === 'playing') {
        serviceGapPeak = Math.max(serviceGapPeak, value.host_now_us - publication.host_now_us);
        predictionPeak = Math.max(predictionPeak, value.frame - value.confirmed);
        for (const { slot, uuid } of affected) {
          const active = value.mesh_observation.relay_peers.includes(uuid);
          const events = transitions[slot];
          if (active !== (events.at(-1)?.active ?? false)) {
            if (events.length === 16) throw new Error('suspension route history exhausted');
            events.push({ ...stamp(), active });
          }
        }
      }
      publication = value;
      const snapshotFrame = lastSnapshot();
      const direct = inputEvidence(directInputs, snapshotFrame);
      const binary = inputEvidence(relayInputs, snapshotFrame);
      const used = [...affected.map(({ uuid }) => binary.used[uuid.replaceAll('-', '')]), ...healthy.map(({ slot }) => direct.used[slot])];
      why = { state: value.state, roster: roster.map(({ slot }) => slot),
        originalStates: Object.fromEntries(Object.entries(originals).map(([slot, channel]) => [slot, channel?.readyState])),
        open: open(), required: requiredRelay, relayPeers: value.mesh_observation.relay_peers,
        missingAffected: affected.map(({ uuid }) => uuid.replaceAll('-', '')).filter(uuid => !(uuid in binary.used)),
        missingHealthy: healthy.map(({ slot }) => slot).filter(slot => !(slot in direct.used)),
        snapshotFrame, directKeys: [...directInputs.keys()], relayKeys: [...relayInputs.keys()], samples: samples?.length ?? -1 };
      if (!samples || value.state !== 'playing'
          || open().length !== roster.length || !requiredRelay.every(uuid => value.mesh_observation.relay_peers.includes(uuid))) return;
      if (used.includes(undefined)) return;
      const latestCommonInput = Math.min(...used);
      const signature = `${value.confirmed}:${latestCommonInput}`;
      if (signature === lastSample) return;
      lastSample = signature;
      if (samples.length === 192) throw new Error('suspension confirmation history exhausted');
      const state = probe.sample({ direct: direct.receipts, relay: binary.receipts }, false);
      samples.push({ state, latestCommonInput });
    },
  });
  const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
  probe.observePacket = (channel, packet, direction) => {
    const peer = peers.get(channel);
    if (!peer || packet[7] !== 0 || !((packet[6] === 5 && packet.length === 62) || (packet[6] === 6 && packet.length === 60))) return;
    const rows = controls[peer.slot];
    if (rows.length >= 1024) throw new Error('suspension control packet inventory exhausted');
    rows.push({ ...stamp(), direction, wire: hex(packet) });
  };
  for (const { slot } of affected) {
    const channel = originals[slot];
    const send = channel.send;
    channel.send = function(data) {
      send.call(this, data);
      if (data instanceof ArrayBuffer) probe.observePacket(this, new Uint8Array(data), 'sent');
      else if (ArrayBuffer.isView(data)) probe.observePacket(this, new Uint8Array(data.buffer, data.byteOffset, data.byteLength), 'sent');
    };
  }
  probe.suspension = {
    open,
    snapshot: includeTrace => ({ prediction_peak: predictionPeak, service_gap_peak_us: serviceGapPeak, original_open_slots: open(),
      ...(includeTrace ? { controls, transitions } : {}) }),
    during: cut => {
      const checkpoint = checkpointAtOrAfter(cut + 2);
      const sample = samples?.find(row => row.state.confirmed >= cut + postFenceSnapshots + 1
        && row.latestCommonInput > cut
        && Math.max(-1, ...Object.keys(row.state.snapshots).map(Number)) >= checkpoint);
      if (!sample) return null;
      samples = null;
      return JSON.stringify(sample.state);
    },
    after: () => frozenAfter ?? { direct: inputEvidence(directInputs, lastSnapshot()).receipts, relay: inputEvidence(relayInputs, lastSnapshot()).receipts },
    why: () => why,
    // Bind the direct and relay receipts to the state that passed the final wait; the later pause
    // sample can retain only newer packets that no longer cover the same snapshot.
    freezeAfter: () => {
      frozenAfter ??= { direct: inputEvidence(directInputs, lastSnapshot()).receipts, relay: inputEvidence(relayInputs, lastSnapshot()).receipts };
      return frozenAfter;
    },
    markPromotion: () => {
      fence = publication.confirmed;
      frozenAfter = null;
      relayInputs.clear();
      directInputs.clear();
      return fence;
    },
  };
}

async function observeMeshSuspension({ pages, before, wait, suspend, silent, inputBoundary }) {
  const affected = index => index === 0 ? [1, 2, 3] : [0];
  const relayByPage = index => silent && index < 2 ? [before[1 - index].uuid] : [];
  const all = action => Promise.all(pages.map(action));
  await all((page, index) => page.evaluate(armMeshSuspension, {
    roster: before.filter((_, remote) => remote !== index).map(({ slot, uuid }) => ({ slot, uuid })),
    affected: affected(index).map(remote => ({ slot: before[remote].slot, uuid: before[remote].uuid })),
    requiredRelay: index === 0 ? relayByPage(index) : [before[0].uuid],
    silentSlot: silent && index === 0 ? before[1].slot : -1,
    postFenceSnapshots: SUSPENSION_POST_FENCE_SNAPSHOTS,
  }));
  const suspension = await suspend('wide-mesh-star', 2100, [0]);
  const initialFrontier = Math.max(...before.map(peer => peer.confirmed), suspension.peers[0].frame_before);
  const suspensionGapUs = suspension.peers[0].gap_us;
  const observations = before.map(peer => ({ confirmed: peer.confirmed,
    confirmationGapUs: peer.scheduling?.confirmation_max_gap_us }));
  const timeout = Math.max(...observations.map(observation => suspensionWaitMs({ ...observation, suspensionGapUs })));
  let during;
  try {
    during = await all(async (page, index) => {
      const handle = await page.waitForFunction(cut => window.fortressWideMesh.suspension.during(cut), initialFrontier, { timeout });
      try { return JSON.parse(await handle.jsonValue()); } finally { await handle.dispose(); }
    });
  } catch (error) {
    if (error.name !== 'TimeoutError') throw new Error('suspended mesh returned an invalid sample: ' + error.message, { cause: error });
    const why = await all(page => page.evaluate(() => window.fortressWideMesh.suspension.why?.() ?? null));
    const measured = JSON.stringify({ timeout_ms: timeout, suspension_gap_us: suspensionGapUs, observations, why });
    throw new Error('suspended mesh did not confirm original gameplay on open channels through relay within ' + measured, { cause: error });
  }
  // Bind every phase history to the same settled collection point. Each page's
  // during sample is captured independently; a relay packet received before one
  // page's sample can carry a sender input that another page had already sent.
  // Refresh all local histories together after every during sample resolves so
  // every post-fence packet is covered by a captured phase history.
  const duringHistories = await all((page, index) => {
    const sample = during[index];
    return page.evaluate(function duringInputs(expected) {
      const state = window.fortressOnline;
      if (!state || state.state !== 'playing' || state.room !== expected.room || state.room_id !== expected.room_id
          || state.game_lifetime !== expected.game_lifetime || state.session_id !== expected.session_id) return null;
      return state.inputs;
    }, { room: sample.room, room_id: sample.room_id, game_lifetime: sample.game_lifetime, session_id: sample.session_id });
  });
  for (const [index, sample] of during.entries()) {
    const inputs = duringHistories[index];
    if (!Array.isArray(inputs) || !Number.isInteger(sample.confirmed) || inputs.length <= sample.confirmed)
      throw new Error('suspended mesh input history did not cover the during sample');
    sample.inputs = inputs;
  }
  const duringFrontier = Math.max(...during.map(peer => peer.confirmed));
  let restored;
  try {
    restored = await all(async (page, index) => {
      await wait(page, expected => {
        const state = window.fortressOnline;
        const active = state.mesh_observation.relay_peers;
        return state.state === 'playing' && state.confirmed >= expected.frontier
          && active.length === expected.relay.length && expected.relay.every(uuid => active.includes(uuid))
          && window.fortressWideMesh.suspension.open().length === 3;
      }, 6500, { frontier: duringFrontier + 1, relay: relayByPage(index) });
      return page.evaluate(() => window.fortressWideMesh.suspension.markPromotion());
    });
  } catch (error) {
    const relay = during.map(peer => ({ slot: peer.slot, confirmed: peer.confirmed, relay: peer.mesh_observation.relay_peers }));
    throw new Error('suspended mesh did not restore the original direct routes after relay confirmation ' + JSON.stringify(relay), { cause: error });
  }
  // Return the route from the accepting predicate. A later read can observe a new
  // silence watch and report a relay route the accepted snapshot never had.
  const after = await all(async (page, index) => {
    const handle = await wait(page, waitForConfirmedRestoredRoute, Math.min(SUSPENSION_WAIT_CAP_MS, timeout * 2), {
      frontier: Math.max(inputBoundary + 1, restored[index] + 12), relay: relayByPage(index),
      checkpoint: retainedCheckpointAtOrAfter(restored[index] + 2),
      hostTime: silent && index < 2 ? during[index].host_now_us + 1250000 : 0,
      direct: before.filter((peer, remote) => remote !== index && !relayByPage(index).includes(peer.uuid)).map(peer => peer.slot),
    });
    try {
      return await handle.jsonValue();
    } finally {
      await handle.dispose();
    }
  });
  // Each page's retained local inputs are the canonical source for the room's snapshots.
  // A route can be accepted while another page's history still lags the accepted
  // confirmation (the paused page resumes ahead of its peers); wait for the histories to
  // cover the frontier and bind them to the accepted samples.
  const frontier = Math.max(...after.map(sample => sample.confirmed));
  if (frontier >= INPUT_HISTORY_CAPACITY)
    throw new Error('suspension accepted frontier exceeds the retained input history ' + JSON.stringify({ frontier, capacity: INPUT_HISTORY_CAPACITY }));
  const histories = await all(async (page, index) => {
    const sample = after[index];
    const expected = { frontier, room: sample.room, room_id: sample.room_id,
      game_lifetime: sample.game_lifetime, session_id: sample.session_id };
    let handle;
    try {
      handle = await wait(page, waitForInputFrontier, Math.min(SUSPENSION_WAIT_CAP_MS, timeout * 2), expected);
    } catch (error) {
      const observed = await page.evaluate(() => ({
        state: window.fortressOnline?.state, inputs: window.fortressOnline?.inputs?.length ?? -1,
        room: window.fortressOnline?.room, room_id: window.fortressOnline?.room_id,
        game_lifetime: window.fortressOnline?.game_lifetime, session_id: window.fortressOnline?.session_id,
      })).catch(() => null);
      throw new Error('suspended mesh input history did not cover the accepted frontier ' + JSON.stringify({ expected, observed }), { cause: error });
    }
    try { return await handle.jsonValue(); } finally { await handle.dispose(); }
  });
  for (const [index, sample] of after.entries()) sample.inputs = histories[index];
  const why = await all(page => page.evaluate(() => window.fortressWideMesh.suspension.why?.() ?? null));
  return { during, restored, suspension, why, after,
    confirmation_wait: { timeout_ms: timeout, suspension_gap_us: suspensionGapUs, pages: observations } };
}

module.exports = { observeMeshSuspension, suspensionWaitMs, waitForConfirmedRestoredRoute, waitForInputFrontier,
  retainedCheckpointAtOrAfter, INPUT_HISTORY_CAPACITY, SUSPENSION_CONFIRMATIONS, SUSPENSION_POST_FENCE_SNAPSHOTS,
  SUSPENSION_WAIT_CAP_MS };
