const { once } = require('node:events');
const fs = require('node:fs');

function holdInputs() {
  const channels = window.fortressResources.channels.filter(channel => channel.id === 3 && channel.readyState === 'open');
  if (channels.length !== 1) throw new Error('replay gate requires one live unreliable channel');
  const channel = channels[0];
  const send = channel.send.bind(channel);
  const session = window.fortressOnline.session_id;
  const packets = [];
  let size = 0;
  let released = 0;
  const hex = bytes => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
  channel.send = bytes => {
    const view = bytes instanceof ArrayBuffer ? new Uint8Array(bytes)
      : ArrayBuffer.isView(bytes) ? new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength) : null;
    if (!view || view.length < 24 || view[6] !== 3) return send(bytes);
    if (hex(view.subarray(8, 24)) !== session || window.fortressOnline.session_id !== session)
      throw new Error('replay gate input changed session');
    if (packets.length >= 256 || size + view.byteLength > 262144) throw new Error('replay gate capacity exceeded');
    packets.push(view.slice());
    size += view.byteLength;
  };
  window.fortressReplayHold = {
    get count() { return packets.length; },
    snapshot: () => ({ packets: packets.map(hex), released, session }),
    release() {
      if (channel.readyState !== 'open' || !packets.length || released) throw new Error('replay gate cannot deliver original packets');
      channel.send = send;
      for (const packet of packets) { send(packet); released++; }
    },
  };
}

function originalInputs() {
  const { uuid, slot, inputs, session_id, room_id } = window.fortressOnline;
  return { uuid, slot, inputs, session_id, room_id };
}

function boundary() {
  const value = window.fortressOnline;
  return {
    state: value.state, frame: value.frame, confirmed: value.confirmed, session_id: value.session_id, room_id: value.room_id,
    finishing: value.replay_finishing, captured: value.replay_captured, code: value.replay_capture_code,
    finish_enabled: value.replay_finish_enabled, resume_enabled: value.replay_resume_enabled, download_enabled: value.replay_enabled,
    status_text: value.replay_status_text, recording: value.replay_observation, command_id: value.command_id,
  };
}

async function clickReplayControl(page, control) {
  const point = await page.evaluate(name => {
    const value = window.fortressOnline;
    const enabled = name === 'download' ? value.replay_enabled : value['replay_' + name + '_enabled'];
    return enabled ? value['replay_' + name + '_center'] : null;
  }, control);
  const canvas = await page.locator('canvas').boundingBox({ timeout: 10000 });
  if (!canvas || !point || point.some(coordinate => !(coordinate > 0 && coordinate < 1)))
    throw new Error('replay ' + control + ' control is disabled or outside the canvas');
  await page.mouse.click(canvas.x + point[0] * canvas.width, canvas.y + point[1] * canvas.height, { delay: 100 });
}

async function closePair(pair) {
  const signal = AbortSignal.timeout(10000);
  const closed = Promise.all([once(pair.socket, 'close', { signal }), once(pair.upstream, 'close', { signal })]);
  pair.socket.destroy();
  pair.upstream.destroy();
  await closed;
  return { path: pair.requestUrl, downstream_destroyed: pair.socket.destroyed, upstream_destroyed: pair.upstream.destroyed };
}

async function runReplayInterruption({ pages, socketEndpoint, proxyPairs, command, wait, resourceCounts, diagnostic }) {
  const [sender, recorder] = pages;
  const onBoth = operation => Promise.all(pages.map(operation));
  const sample = async () => {
    await command(recorder, 'sample_replay');
    return recorder.evaluate(boundary);
  };
  const rounds = [];
  for (const mode of ['delivery', 'interruption']) {
    const previous = await onBoth(page => page.evaluate(resourceCounts));
    const tag = index => '/v3/ws?replay=' + mode + '-' + index;
    const options = index => ({ endpoint: socketEndpoint + tag(index).slice('/v3/ws'.length), name: 'Player ' + (index + 1) });
    await command(sender, 'create', options(0));
    await wait(sender, () => window.fortressOnline.state === 'lobby' && window.fortressOnline.room !== '');
    const room = await sender.evaluate(() => window.fortressOnline.room);
    await command(recorder, 'join', { ...options(1), room });
    await onBoth(page => wait(page, () => window.fortressOnline.ready_enabled));
    await onBoth((page, index) => command(page, 'ready', { record_replay: index === 1 }));
    await wait(sender, () => window.fortressOnline.start_enabled);
    await command(sender, 'start');
    await onBoth(page => wait(page, () => window.fortressOnline.confirmed >= 100, 90000));
    const live = await onBoth(page => page.evaluate(resourceCounts));
    const pairs = Array.from(proxyPairs);
    const pair = pairs.find(candidate => candidate.requestUrl === tag(1));
    if (pairs.length !== 2 || !pair || !pairs.some(candidate => candidate.requestUrl === tag(0))
        || live.some((sample, index) => sample.websockets !== previous[index].websockets + 1 || sample.websockets - sample.websockets_closed !== 1))
      throw new Error('replay fixture did not own both original signaling sockets');

    await sender.keyboard.down('KeyW');
    await wait(sender, () => window.fortressOnline.inputs.includes(4));
    const movingFrame = await sender.evaluate(() => window.fortressOnline.inputs.indexOf(4));
    await wait(recorder, frame => window.fortressOnline.confirmed >= frame, 30000, movingFrame);
    await sender.evaluate(holdInputs);
    await wait(sender, () => window.fortressReplayHold.count > 0);
    // Stop at the actual prediction horizon so in-flight older packets have finished confirming.
    await wait(recorder, () => window.fortressOnline.replay_finish_enabled && window.fortressOnline.frame - window.fortressOnline.confirmed === 8);
    await clickReplayControl(recorder, 'finish');
    await wait(recorder, () => window.fortressOnline.replay_status_text.includes('Finishing replay: waiting for confirmed inputs and correction.'));
    const pending = await sample();
    await wait(sender, cutoff => window.fortressOnline.inputs.length >= cutoff, 30000, pending.frame);
    const held = await sender.evaluate(() => window.fortressReplayHold.snapshot());
    const originals = await onBoth(page => page.evaluate(originalInputs));

    let cut = null;
    let resumed = null;
    if (mode === 'interruption') {
      cut = await closePair(pair);
      await wait(recorder, () => window.fortressOnline.state === 'failed');
    } else {
      await clickReplayControl(recorder, 'resume');
      await wait(recorder, () => !window.fortressOnline.replay_finishing && window.fortressOnline.replay_finish_enabled);
      resumed = await sample();
      await clickReplayControl(recorder, 'finish');
      await wait(recorder, () => window.fortressOnline.replay_finishing && window.fortressOnline.replay_resume_enabled);
      await sender.evaluate(() => window.fortressReplayHold.release());
      await wait(recorder, () => window.fortressOnline.replay_captured);
    }
    await sender.keyboard.up('KeyW');
    await wait(recorder, expected => window.fortressOnline.replay_status_text.includes(expected), 30000, mode === 'interruption'
      ? 'Final-state evidence unavailable:' : 'Replay final state captured.');
    const settled = await sample();
    const after = await sender.evaluate(() => window.fortressReplayHold.snapshot());
    // Sample again after a bridge turn so it has observed the newest held sends.
    await command(sender, 'sample_replay');
    const finalSender = await sender.evaluate(originalInputs);
    const beforeLeave = await onBoth(page => page.evaluate(resourceCounts));
    const click = await Promise.allSettled([
      recorder.waitForEvent('download', { timeout: 10000 }), Promise.resolve().then(() => clickReplayControl(recorder, 'download')),
    ]);
    const failures = click.filter(outcome => outcome.status === 'rejected').map(outcome => outcome.reason);
    if (failures.length) throw new AggregateError(failures, 'replay download click failed');
    const download = click[0].value;
    const artifact = diagnostic.replace('-events.log', '-' + mode + '.frrp');
    await download.saveAs(artifact);
    const bytes = fs.readFileSync(artifact);
    if (bytes.length > 16384) throw new Error('replay interruption download exceeds the 16 KiB witness bound');
    await command(recorder, 'validate_replay', { hex: bytes.toString('hex') });
    const playback = await recorder.evaluate(() => window.fortressOnline.replay_playback);
    await onBoth(page => command(page, 'leave'));
    await onBoth(page => wait(page, () => {
      const resources = window.fortressResources;
      return window.fortressOnline.state === 'offline' && resources.channels.every(channel => channel.readyState === 'closed')
        && resources.connections.every(connection => connection.connectionState === 'closed' && connection.iceConnectionState === 'closed')
        && resources.websockets.every(socket => socket.readyState === WebSocket.CLOSED);
    }));
    if (proxyPairs.size !== 0) throw new Error('replay witness left signaling proxy pairs open');
    rounds.push({ mode, room, pending, originals, held, cut, resumed, settled, after, final_sender: finalSender, live, before_leave: beforeLeave,
      download: { filename: download.suggestedFilename(), hex: bytes.toString('hex'), playback },
      teardown: await onBoth(page => page.evaluate(resourceCounts)) });
  }
  return { passed: true, rounds };
}

module.exports = { runReplayInterruption };
