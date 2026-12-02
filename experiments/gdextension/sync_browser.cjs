const { chromium } = require(process.env.FORTRESS_PLAYWRIGHT_PACKAGE);
const { createHash } = require('node:crypto');
const path = require('node:path');

async function main() {
  const [directory, moduleName] = process.argv.slice(2);
  const origin = 'http://127.0.0.1';
  const browser = await chromium.launch({
    headless: true, executablePath: process.env.FORTRESS_CHROMIUM_EXECUTABLE,
    args: ['--enable-unsafe-swiftshader', '--use-angle=swiftshader'],
  });
  let result;
  try {
    const page = await browser.newPage({ serviceWorkers: 'block' });
    const errors = [];
    page.on('pageerror', error => {
      console.error(error);
      errors.push(error.message);
    });
    page.on('console', message => {
      if (message.type() === 'error') errors.push(message.text());
      console.error(message.text());
    });
    const mime = { '.wasm': 'application/wasm', '.js': 'application/javascript', '.html': 'text/html' };
    await page.route('**/*', async route => {
      const url = new URL(route.request().url());
      if (url.origin !== origin || !/^\/[a-zA-Z0-9_.-]+$/.test(url.pathname) || /\/\.{1,2}$/.test(url.pathname))
        return route.abort();
      const filename = path.join(directory, url.pathname.slice(1));
      return route.fulfill({ path: filename, contentType: mime[path.extname(filename)], headers: {
        'cross-origin-opener-policy': 'same-origin', 'cross-origin-embedder-policy': 'require-corp',
      } });
    });
    const prefix = 'FORTRESS_NATIVE_SYNC ';
    const witness = page.waitForEvent('console', { predicate: event => event.text().startsWith(prefix), timeout: 60000 });
    const module = page.waitForResponse(origin + '/' + moduleName, { timeout: 60000 });
    const [, message, response] = await Promise.all([page.goto(origin + '/index.html'), witness, module]);
    if (!response.ok()) throw new Error('WebAssembly module failed to load');
    const moduleSha256 = createHash('sha256').update(await response.body()).digest('hex');
    if (errors.length) throw new Error(JSON.stringify(errors));
    result = { ...JSON.parse(message.text().slice(prefix.length)), chromium: browser.version(), module_sha256: moduleSha256 };
  } finally {
    await browser.close();
  }
  console.log('NATIVE_SYNC_BROWSER ' + JSON.stringify(result));
}

main().catch(error => { console.error(error); process.exitCode = 1; });
