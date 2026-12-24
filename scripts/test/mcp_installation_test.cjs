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
let browser, server, origin;

before(async () => {
  server = http.createServer(async (request, response) => {
    const path = new URL(request.url, 'http://localhost').pathname.replace(/\/$/, '/index.html');
    const file = resolve(root, '.' + path);
    try {
      if (!file.startsWith(root + sep)) throw new Error();
      const content = await readFile(file);
      response.setHeader('Content-Type', ({
        html: 'text/html; charset=utf-8', css: 'text/css', js: 'text/javascript', png: 'image/png'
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
      page.on('response', res => { if (res.status() >= 400) errors.push(res.url()); });
      await page.goto(origin + prefix);
      assert.equal(await page.locator('a[href="' + plugin + '"]').count(), 1);
      await page.locator('a[href="mcp.html"]').click();
      assert.equal(await page.locator('html').getAttribute('lang'), lang);
      assert.equal(await page.locator('.plugin').getAttribute('href'), plugin);
      assert.equal(await page.locator('#server').textContent(), manifest.remotes[0].url);
      const registry = await page.getByText(manifest.name, {exact: true}).getAttribute('href');
      assert.equal(registry, 'https://registry.modelcontextprotocol.io/v0.1/servers/' + encodeURIComponent(manifest.name) + '/versions/latest');
      await page.locator('summary').click();
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
      for (const name of ['prompt', 'server']) {
        const content = await page.locator('#' + name).textContent();
        assert.ok(content.includes(manifest.remotes[0].url));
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
  for (const value of ['버디스터디', 'BuddyStudy', plugin, manifest.name, manifest.remotes[0].url])
    assert.ok(guide.includes(value), value);
  for (const prefix of ['', 'en/', 'ja/']) {
    const address = new URL(prefix + 'mcp.html', manifest.websiteUrl).href;
    assert.ok(guide.includes(address));
    assert.ok(sitemap.includes('<loc>' + address + '</loc>'));
  }
});
