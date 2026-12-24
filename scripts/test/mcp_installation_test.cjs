// Run with Playwright and Chrome available. The fixture only serves local Pages files.
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { readFile, access } = require('node:fs/promises');
const { resolve, sep } = require('node:path');
const http = require('node:http');
const { chromium } = require('playwright');
const root = resolve(__dirname, '../../docs');
const manifest = require('../../server.json');
const plugin = 'https://chatgpt.com/plugins/plugin_asdk_app_6ae65ced3f908191ba7ddf9ba790bd25';
const install = plugin + '?open_in_app';
const account = 'https://apps.apple.com/app/id6774108938';
const settings = 'https://chatgpt.com/settings/plugins-settings';
let browser, server, origin;

before(async () => {
  server = http.createServer(async (request, response) => {
    const path = new URL(request.url, 'http://localhost').pathname.replace(/\/$/, '/index.html');
    const file = resolve(root, '.' + path);
    try {
      if (!file.startsWith(root + sep)) throw new Error();
      const content = await readFile(file);
      response.setHeader('Content-Type', ({
        html: 'text/html; charset=utf-8', css: 'text/css', js: 'text/javascript', png: 'image/png', svg: 'image/svg+xml'
      })[file.split('.').pop()] || 'application/octet-stream');
      response.end(content);
    } catch {
      response.writeHead(404).end();
    }
  });
  await new Promise(done => server.listen(0, '127.0.0.1', done));
  origin = 'http://127.0.0.1:' + server.address().port;
  browser = await chromium.launch({channel: 'chrome', headless: true});
});
after(async () => { await browser?.close(); server?.close(); });

for (const lang of ['ko', 'en', 'ja']) {
  test(lang + ' links to the pinned plugin, copies the registry URL and explains consent', async () => {
    const prefix = lang === 'ko' ? '/' : '/' + lang + '/';
    const context = await browser.newContext({
      viewport: {width: 375, height: 812}, permissions: ['clipboard-write', 'clipboard-read']
    });
    try {
      const page = await context.newPage();
      const errors = [];
      page.on('pageerror', error => errors.push(error.message));
      page.on('console', msg => {
        if (['warning', 'error'].includes(msg.type())) errors.push(msg.text());
      });
      page.on('response', res => { if (res.status() >= 400) errors.push(res.url()); });
      await page.goto(origin + prefix);
      assert.equal(await page.locator('a[href="' + plugin + '"]').count(), 1);
      assert.equal(await page.locator('header .plugin-install').getAttribute('href'), install);
      await page.locator('a[href="mcp.html"]').click();
      assert.equal(page.url(), origin + prefix + 'mcp.html');
      assert.match(await page.title(), /BuddyStudy MCP/);
      assert.equal(await page.locator('vite-error-overlay, nextjs-portal').count(), 0);
      assert.ok(await page.locator('main h1').innerText());
      assert.ok(await page.locator('.setup img').evaluate(img => img.complete && img.naturalWidth > 0));
      assert.equal(await page.locator('html').getAttribute('lang'), lang);
      assert.equal(await page.locator('.setup .plugin').getAttribute('href'), install);
      assert.equal(await page.locator('.setup .signup a').getAttribute('href'), account);
      const button = await page.locator('.plugin').boundingBox();
      assert.ok(button.height >= 44 && button.y + button.height < 650);
      assert.equal(await page.locator('#server').isVisible(), false);
      await page.locator('#reconnect > summary').click();
      assert.equal(await page.locator('#reconnect a').first().getAttribute('href'), plugin);
      assert.equal(await page.locator('#reconnect a').last().getAttribute('href'), settings);
      assert.match(await page.locator('#reconnect').innerText(), /GYUMIN HWANGBO/);
      await page.locator('#codex > summary').click();
      assert.equal(await page.locator('#server').textContent(), manifest.remotes[0].url);
      const registry = await page.getByText(manifest.name, {exact: true}).getAttribute('href');
      assert.equal(registry, 'https://registry.modelcontextprotocol.io/v0.1/servers/' + encodeURIComponent(manifest.name) + '/versions/latest');
      await page.locator('#codex details summary').click();
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
      for (const name of ['first', 'prompt', 'server']) {
        const content = await page.locator('#' + name).textContent();
        if (name === 'first') assert.match(content, /BuddyStudy/);
        else assert.ok(content.includes(manifest.remotes[0].url));
        await page.locator('[data-copy="' + name + '"]').click();
        await page.waitForFunction(async text => await navigator.clipboard.readText() === text, content, {timeout: 3000});
      }
      for (const href of await page.locator('a').evaluateAll(links => links.map(a => a.href))) {
        const url = new URL(href);
        if (url.origin === origin) await access(resolve(root, '.' + url.pathname));
      }
      await page.locator('a[href^="codex-connection-"]').click();
      assert.match(await page.locator('h1').innerText(), /Codex/);
      assert.equal(await page.locator('a[href="https://api.ghkdqhrbals.org/oauth/manage"]').count(), 1);
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
      assert.deepEqual(errors, []);
    } finally { await context.close(); }
  });
}

test('the site index and machine-readable guide resolve the same public installation', async () => {
  const sitemap = await readFile(resolve(root, 'sitemap.xml'), 'utf8');
  const guide = await readFile(resolve(root, 'llms.txt'), 'utf8');
  for (const value of ['버디스터디', 'BuddyStudy', plugin, install, account, manifest.name, manifest.remotes[0].url])
    assert.ok(guide.includes(value), value);
  for (const prefix of ['', 'en/', 'ja/']) {
    const address = new URL(prefix + 'mcp.html', manifest.websiteUrl).href;
    assert.ok(guide.includes(address));
    assert.ok(sitemap.includes('<loc>' + address + '</loc>'));
  }
});

test('installation, sign-up, the example and direct connection work without scripts', async () => {
  const ctx = await browser.newContext({ javaScriptEnabled: false, viewport: { width: 320, height: 640 } });
  try {
    const page = await ctx.newPage();
    await page.goto(origin + '/mcp.html');
    assert.equal(await page.locator('.plugin').getAttribute('href'), install);
    assert.equal(await page.locator('button:visible').count(), 0);
    assert.ok(await page.locator('#first').isVisible());
    assert.ok(await page.locator('.signup a').isVisible());
    await page.locator('#codex > summary').click();
    assert.equal(await page.locator('#server').innerText(), manifest.remotes[0].url);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  } finally { await ctx.close(); }
});

test('blocked clipboard keeps the exact text selected for manual copy', async () => {
  const page = await browser.newPage();
  try {
    await page.addInitScript(() => {
      Object.defineProperty(navigator, 'clipboard', {value: {
        writeText: async () => { throw new Error('No clipboard permission'); }
      }});
    });
    await page.goto(origin + '/mcp.html');
    const copy = page.locator('[data-copy="first"]');
    await copy.click();
    assert.equal(await copy.innerText(), await copy.getAttribute('data-failure'));
    assert.equal(await page.evaluate(() => getSelection().toString()), await page.locator('#first').innerText());
  } finally { await page.close(); }
});

test('the published package and MCP Registry describe the same release and remote', () => {
  const pkg = require('../../plugins/buddystudy/plugin.json');
  const server = require('../../plugins/buddystudy/mcp.json').mcpServers[pkg.name];
  assert.equal(pkg.version, manifest.version);
  assert.equal(pkg.extensions['com.openai'].interface.displayName, manifest.title);
  assert.ok(manifest.name.endsWith('/' + pkg.name));
  assert.deepEqual(manifest.remotes, [{type: server.type, url: server.url}]);
  const base = new URL(server.url);
  base.search = '';
  assert.equal(server.extensions['com.openai'].auth.resource, base.href);
});
