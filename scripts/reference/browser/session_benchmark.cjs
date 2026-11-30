// Run one exported benchmark in a fresh browser process.
const browsers = require(process.env.FORTRESS_PLAYWRIGHT_PACKAGE);
const fs = require('node:fs/promises');
const http = require('node:http');
const path = require('node:path');

function observeWasmCapacity() {
  const memories = new Set();
  const capacity = memory => memory.buffer.byteLength;
  window.fortressWasmCapacity = () => memories.size === 1 ? capacity([...memories][0]) : 0;
  for (const method of ['instantiate', 'instantiateStreaming']) {
    const instantiate = WebAssembly[method];
    if (!instantiate) continue;
    WebAssembly[method] = async function (source, imports) {
      const result = await instantiate.call(this, source, imports);
      const instance = result.instance ?? result;
      const importsByModule = Object.values(imports ?? {});
      const values = [...Object.values(instance.exports), ...importsByModule.flatMap(Object.values)];
      for (const value of values) {
        if (value instanceof WebAssembly.Memory) memories.add(value);
      }
      return result;
    };
  }
}

async function measureKnownGrowth(page) {
  await page.goto('about:blank');
  return page.evaluate(async () => {
    // A module exporting one 64 KiB memory page with a two-page maximum.
    const binary = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 5, 4, 1, 1, 1, 2, 7, 10, 1, 6, 109, 101, 109, 111, 114, 121, 2, 0]);
    const { instance } = await WebAssembly.instantiate(binary);
    const before = window.fortressWasmCapacity();
    instance.exports.memory.grow(1);
    return [before, window.fortressWasmCapacity()];
  });
}

async function main() {
  const root = path.resolve(process.argv[2]);
  const mime = { html: 'text/html', js: 'application/javascript', wasm: 'application/wasm', pck: 'application/octet-stream', png: 'image/png' };
  const server = http.createServer(async (request, response) => {
    const file = /^\/(index(?:\.[a-z][a-z-]*)+)$/.exec(request.url)?.[1];
    try {
      if (!file) throw new Error('unknown asset');
      const data = await fs.readFile(path.join(root, file));
      response.writeHead(200, { 'Content-Type': mime[file.split('.').at(-1)] ?? 'application/octet-stream' });
      response.end(data);
    } catch {
      response.writeHead(404).end();
    }
  });
  let browser;
  let result;
  const errors = [];
  const failures = [];
  try {
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(0, '127.0.0.1', resolve);
    });
    const name = process.env.FORTRESS_BENCHMARK_BROWSER;
    const options = { headless: name === 'chromium', executablePath: process.env.FORTRESS_BENCHMARK_EXECUTABLE };
    if (name === 'chromium') {
      options.args = ['--no-sandbox', '--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'];
    } else if (name === 'firefox') {
      options.firefoxUserPrefs = { 'webgl.force-enabled': true, 'webgl.disabled': false, 'toolkit.shutdown.fastShutdownStage': 0 };
    }
    browser = await browsers[name].launch(options);
    const page = await browser.newPage();
    await page.addInitScript(observeWasmCapacity);
    const capacityControl = await measureKnownGrowth(page);
    if (capacityControl[0] !== 65536 || capacityControl[1] !== 131072) {
      throw new Error('WebAssembly capacity control did not observe one page of growth');
    }
    page.on('pageerror', error => errors.push(error.message));
    page.on('requestfailed', request => errors.push(request.failure()?.errorText));
    page.on('response', response => {
      if (response.status() >= 400) errors.push(`asset request returned ${response.status()}`);
    });
    page.on('console', message => {
      if (message.type() === 'error') errors.push(message.text());
    });
    await page.goto(`http://127.0.0.1:${server.address().port}/index.html`);
    const handle = await page.waitForFunction(() => document.body.dataset.fortressBenchmark, null, { timeout: 90000 });
    const benchmark = JSON.parse(await handle.jsonValue());
    benchmark.wasm_capacity_control = capacityControl;
    result = { name, browser: browser.version(), benchmark };
  } catch (error) {
    failures.push(error);
  } finally {
    try { if (browser) await browser.close(); } catch (error) { failures.push(error); }
    try {
      if (server.listening) await new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
    } catch (error) { failures.push(error); }
  }
  if (errors.length) failures.push(new Error(JSON.stringify(errors)));
  if (failures.length) throw new AggregateError(failures, "browser benchmark failed");
  console.log('FORTRESS_SESSION_BENCHMARK ' + JSON.stringify(result));
  if (result.benchmark.failure) process.exitCode = 2;
}

main().catch(error => {
  process.exitCode = 1;
  console.error(error);
});
