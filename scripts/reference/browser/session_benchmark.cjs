// Run one exported benchmark in a fresh Chromium process.
const { chromium } = require(process.env.FORTRESS_PLAYWRIGHT_PACKAGE);
const fs = require('node:fs/promises');
const http = require('node:http');
const path = require('node:path');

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
    browser = await chromium.launch({
      headless: true,
      executablePath: process.env.FORTRESS_CHROMIUM_EXECUTABLE,
      args: ['--no-sandbox', '--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'],
    });
    const page = await browser.newPage();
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
    result = { browser: browser.version(), benchmark: JSON.parse(await handle.jsonValue()) };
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
