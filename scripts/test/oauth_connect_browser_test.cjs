// Local UI fixture only: this does not verify SMTP, OAuth token exchange or ChatGPT.
// Run with Playwright resolvable: node --test scripts/test/oauth_connect_browser_test.cjs
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const fs = require('node:fs/promises');
const path = require('node:path');
const { chromium } = require('playwright');

const staticRoot = path.resolve(__dirname, '../../backend/tutor/src/main/resources/static');
const requestId = 'A'.repeat(43);
let browser, server, baseUrl;
let calls = [];
let expiredSession = false;
let managementOnly = false;
let session;

before(async () => {
  server = http.createServer(async (request, response) => {
    const url = new URL(request.url, 'http://localhost');
    const json = (body, status = 200) => {
      response.writeHead(status, { 'Content-Type': 'application/json' });
      response.end(JSON.stringify(body));
    };
    if (request.method === 'POST' || url.pathname === '/oauth/login-options') {
      let raw = '';
      for await (const chunk of request) raw += chunk;
      const body = raw ? JSON.parse(raw) : {};
      calls.push({ path: url.pathname, body });
      switch (url.pathname) {
        case '/oauth/login-options': return json({ providers: ['google', 'apple'] });
        case '/oauth/session': return expiredSession ? json({ error: 'invalid_request' }, 400) : json(session);
        case '/oauth/login-state': return json({ verified: false, managementOnly });
        case '/oauth/password': return json({ verified: body.email === 'reviewer@example.test' && body.password === 'fixture-only-password' });
        case '/oauth/email-code': return json({ sent: true });
        case '/oauth/verify': return json({ verified: body.code === '12345678' });
        case '/oauth/terms': return json([]);
        case '/oauth/consent': return json({ redirect: '/fixture/callback?code=test-code&state=test-state' });
        default: return json({ error: 'unexpected_fixture_request' }, 404);
      }
    }
    if (url.pathname === '/fixture/callback') {
      response.writeHead(200, { 'Content-Type': 'text/plain' });
      response.end('Authorization received');
      return;
    }
    if (url.pathname === '/favicon.ico') { response.writeHead(204); response.end(); return; }
    const relative = url.pathname.replace(/^\//, '');
    if (!relative.startsWith('oauth/') || relative.includes('..')) { response.writeHead(404); response.end(); return; }
    try {
      const content = await fs.readFile(path.join(staticRoot, relative));
      const extension = path.extname(relative);
      response.writeHead(200, { 'Content-Type': ({ '.html': 'text/html', '.js': 'application/javascript', '.css': 'text/css', '.svg': 'image/svg+xml' })[extension] || 'application/octet-stream' });
      response.end(content);
    } catch { response.writeHead(404); response.end(); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  baseUrl = `http://127.0.0.1:${server.address().port}`;
  browser = await chromium.launch({ channel: 'chrome', headless: true });
});

after(async () => {
  await browser?.close();
  if (server) await new Promise(resolve => server.close(resolve));
});

async function openPage(query = `?id=${requestId}`, options = {}) {
  calls = [];
  session = options.session || { clientName: 'ChatGPT', scopes: ['learning:read', 'profile:read'] };
  expiredSession = !!options.expired;
  managementOnly = !!options.manage;
  const context = await browser.newContext({ locale: options.locale || 'en-US', viewport: options.viewport || { width: 1000, height: 850 } });
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', entry => { if (entry.type() === 'error') errors.push(entry.text()); });
  await page.goto(`${baseUrl}/oauth/connect.html${query}`);
  await page.waitForFunction(() => document.querySelector('.page').dataset.stage === 'entry' || !document.getElementById('login-password').disabled);
  assert.equal(await page.title(), 'BuddyStudy 계정 연결');
  return { context, page, errors };
}

async function capture(page, name) {
  if (!process.env.OAUTH_BROWSER_EVIDENCE_DIR) return;
  await fs.mkdir(process.env.OAUTH_BROWSER_EVIDENCE_DIR, { recursive: true });
  await page.screenshot({ path: path.join(process.env.OAUTH_BROWSER_EVIDENCE_DIR, `${name}.png`), fullPage: true });
}

test('password entry signs in without requesting an email code and keeps consent explicit', async () => {
  const { context, page, errors } = await openPage();
  try {
    assert.equal(await page.getByRole('button', { name: 'Sign in with a password', exact: true }).isVisible(), true);
    assert.equal(await page.getByRole('button', { name: 'Sign in with an email code', exact: true }).isVisible(), true);
    assert.equal(await page.getByRole('button', { name: 'Sign in with Google', exact: true }).isVisible(), true);
    assert.equal(await page.getByRole('button', { name: 'Sign in with Apple', exact: true }).isVisible(), true);
    await capture(page, 'password-chooser-desktop');
    await page.getByRole('button', { name: 'Sign in with a password', exact: true }).click();
    assert.equal(await page.locator('#password').isVisible(), true);
    assert.equal(await page.locator('#password').getAttribute('required'), '');
    await page.getByLabel('Account email', { exact: true }).fill('reviewer@example.test');
    await page.getByLabel('Password', { exact: true }).fill('fixture-only-password');
    await capture(page, 'password-form-desktop');
    await page.getByRole('button', { name: 'Sign in', exact: true }).click();
    await page.locator('#consent').waitFor({ state: 'visible' });
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#screen-title').innerText(), 'Connect to ChatGPT');
    assert.match(await page.locator('#connection-duration').innerText(), /15 minutes/);
    assert.equal(calls.filter(call => ['/oauth/email-code', '/oauth/verify', '/oauth/consent'].includes(call.path)).length, 0);
    const passwordCalls = calls.filter(call => call.path === '/oauth/password');
    assert.equal(passwordCalls.length, 1);
    assert.equal(passwordCalls[0].body.id, requestId);
    assert.equal(passwordCalls[0].body.password, 'fixture-only-password');
    await page.getByRole('button', { name: 'Allow connection', exact: true }).click();
    await page.waitForURL(baseUrl + '/fixture/callback?code=test-code&state=test-state');
    assert.deepEqual(calls.filter(call => call.path === '/oauth/consent').map(call => call.body), [
      { id: requestId, allow: true }
    ]);
    assert.deepEqual(errors, []);
  } finally { await context.close(); }
});

test('a throttled password request shows when to retry', async () => {
  const { context, page } = await openPage();
  try {
    await page.route('**/oauth/password', route => route.fulfill({ status: 429, json: { error: 'too_many_attempts' } }));
    await page.locator('#login-password').click();
    await page.locator('#email').fill('reviewer@example.test');
    await page.locator('#password').fill('fixture-only-password');
    await page.locator('#email-submit').click();
    await page.getByText('Too many sign-in attempts. Start the connection again in an hour.').waitFor();
    assert.equal(await page.locator('#consent').isVisible(), false);
    assert.equal(await page.locator('#password').inputValue(), '');
  } finally { await context.close(); }
});

test('email-code entry still works and switching methods clears the password', async () => {
  const { context, page, errors } = await openPage();
  try {
    await page.locator('#login-password').click();
    await page.locator('#password').fill('do-not-retain');
    await page.getByRole('button', { name: 'Sign in with a code', exact: true }).click();
    assert.equal(await page.locator('#password').isVisible(), false);
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#password').getAttribute('required'), null);
    await page.locator('#back-to-methods').click();
    await page.getByRole('button', { name: 'Sign in with an email code', exact: true }).click();
    await page.getByLabel('Account email', { exact: true }).fill('reviewer@example.test');
    await page.getByRole('button', { name: 'Send verification code', exact: true }).click();
    await page.locator('#code-form').waitFor({ state: 'visible' });
    await page.getByLabel('8-digit verification code', { exact: true }).fill('12345678');
    await page.getByRole('button', { name: 'Verify', exact: true }).click();
    await page.locator('#consent').waitFor({ state: 'visible' });
    assert.equal(calls.filter(call => call.path === '/oauth/email-code').length, 1);
    assert.equal(calls.filter(call => call.path === '/oauth/password').length, 0);
    assert.deepEqual(errors, []);
  } finally { await context.close(); }
});

test('missing or malformed connection requests show recovery instead of dead login forms', async () => {
  for (const query of ['', '?id=invalid']) {
    const { context, page, errors } = await openPage(query);
    try {
      assert.equal(await page.locator('#login').isVisible(), false);
      assert.equal(await page.getByRole('heading', { name: 'Start a new sign-in' }).isVisible(), true);
      assert.match(await page.locator('#screen-description').innerText(), /Start a new BuddyStudy connection in ChatGPT or Codex/);
      assert.equal(await page.getByRole('link', { name: 'Manage connected apps' }).getAttribute('href'), '/oauth/manage');
      const guide = page.getByRole('link', {name: 'Installation and connection guide'});
      assert.equal(await guide.getAttribute('href'), 'https://ghkdqhrbals.github.io/buddy-studdy/en/mcp.html');
      await page.locator('#language').click();
      assert.equal(await page.getByRole('link', {name: '설치 및 연결 방법'}).getAttribute('href'), 'https://ghkdqhrbals.github.io/buddy-studdy/mcp.html');
      assert.equal(calls.length, 0);
      assert.deepEqual(errors, []);
      if (!query) await capture(page, 'missing-connection-desktop');
    } finally { await context.close(); }
  }
});

test('expired connection requests hide login and offer a fresh entry', async () => {
  const { context, page } = await openPage(`?id=${requestId}`, { expired: true });
  try {
    await page.locator('#connection-entry').waitFor({ state: 'visible' });
    assert.equal(await page.locator('#login').isVisible(), false);
    assert.match(await page.locator('#message').innerText(), /This request expired/);
    assert.ok(await page.locator('#install-guide').isVisible());
    assert.equal(await page.locator('#create-account').isVisible(), false);
    assert.equal(calls.filter(call => ['/oauth/password', '/oauth/email-code'].includes(call.path)).length, 0);
  } finally { await context.close(); }
});

test('Korean mobile chooser and password form remain readable and localized', async () => {
  const { context, page, errors } = await openPage(`?id=${requestId}`, { locale: 'ko-KR', viewport: { width: 390, height: 844 } });
  try {
    await capture(page, 'password-chooser-mobile-ko');
    await page.getByRole('button', { name: '비밀번호로 로그인', exact: true }).click();
    assert.equal(await page.getByRole('button', { name: '로그인', exact: true }).isVisible(), true);
    assert.equal(await page.getByRole('heading', { name: '이메일·비밀번호 로그인', exact: true }).isVisible(), true);
    assert.equal(await page.getByLabel('비밀번호', { exact: true }).isVisible(), true);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true);
    await capture(page, 'password-form-mobile-ko');
    await page.getByRole('button', { name: 'English', exact: true }).click();
    assert.equal(await page.getByRole('button', { name: 'Sign in', exact: true }).isVisible(), true);
    assert.equal(await page.getByRole('heading', { name: 'Email and password', exact: true }).isVisible(), true);
    assert.deepEqual(errors, []);
  } finally { await context.close(); }
});

test('email-only chooser fits a narrow dark viewport without a social separator', async () => {
  const { context, page, errors } = await openPage(undefined, { locale: 'ko-KR', viewport: { width: 320, height: 640 } });
  try {
    await page.emulateMedia({ colorScheme: 'dark' });
    await page.route('**/oauth/login-options', route => route.fulfill({ json: { providers: [] } }));
    await page.reload();
    await page.waitForFunction(() => !document.querySelector('#login-password').disabled);
    assert.equal(await page.locator('.method-divider').isVisible(), false);
    assert.ok(await page.locator('#screen-title').evaluate(node => node.getBoundingClientRect().height > 20));
    assert.ok(await page.locator('.brand').evaluate(img => img.naturalWidth > 0));
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    await capture(page, 'email-only-dark-mobile-ko');
    await page.locator('#login-email').click();
    assert.equal(await page.getByLabel('계정 이메일').isVisible(), true);
    assert.deepEqual(errors, []);
  } finally { await context.close(); }
});

test('Codex consent follows the server session and shows only the requested permissions', async () => {
  const session = { clientName: 'Codex', scopes: ['learning:read', 'learning:write', 'offline_access'] };
  const { context, page, errors } = await openPage(`?id=${requestId}&clientName=ChatGPT`, {
    session, locale: 'ko-KR', viewport: { width: 390, height: 844 }
  });
  try {
    assert.match(await page.locator('#screen-description').innerText(), /Codex/);
    await page.locator('#login-password').click();
    await page.locator('#email').fill('reviewer@example.test');
    await page.locator('#password').fill('fixture-only-password');
    await page.locator('#email-submit').click();
    await page.locator('#consent').waitFor({ state: 'visible' });
    assert.equal(await page.locator('#screen-title').innerText(), 'Codex에 연결');
    assert.equal(await page.locator('#permission-title').innerText(), 'Codex에 허용할 권한');
    assert.match(await page.locator('#connection-duration').innerText(), /30일/);
    assert.match(await page.locator('#connection-notice').getAttribute('href'), /\/codex-connection-2026-12-24.html$/);
    assert.equal(await page.locator('[data-scope="profile:read"]').isVisible(), false);
    assert.equal(await page.locator('[data-scope="learning:delete"]').isVisible(), false);
    assert.equal(await page.locator('li[data-scope="learning:write"]').isVisible(), true);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    await capture(page, 'codex-consent-mobile');
    await page.locator('#language').click();
    assert.equal(await page.locator('#screen-title').innerText(), 'Connect to Codex');
    assert.match(await page.locator('#connection-notice').getAttribute('href'), /\/en\/codex-connection-2026-12-24.html$/);
    assert.equal(calls.some(call => call.path === '/oauth/consent'), false);
    assert.deepEqual(errors, []);
  } finally { await context.close(); }
});

test('first-time visitors can open the public app without sharing or replacing the OAuth request', async () => {
  for (const clientName of ['ChatGPT', 'Codex']) {
    const {context, page, errors} = await openPage(undefined, {
      session: {clientName, scopes: ['learning:read']}, locale: 'ko-KR', viewport: {width: 320, height: 640}
    });
    try {
      const link = page.getByRole('link', {name: 'iPhone 앱에서 가입하기'});
      assert.equal(await link.getAttribute('href'), 'https://apps.apple.com/app/id6774108938');
      assert.equal(await link.getAttribute('target'), '_blank');
      assert.equal(await link.getAttribute('rel'), 'noopener noreferrer');
      assert.equal(await page.locator('#install-guide').isVisible(), false);
      assert.ok(await page.locator('#login-apple').isVisible());
      assert.ok(await page.locator('#login-google').isVisible());
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      await page.locator('#language').click();
      const create = page.getByRole('link', {name: 'Create an account in the iPhone app'});
      const previous = page.url();
      let referrer;
      await context.route('https://apps.apple.com/**', route => {
        referrer = route.request().headers().referer || '';
        return route.fulfill({contentType: 'text/plain', body: 'Store fixture'});
      });
      const [store] = await Promise.all([context.waitForEvent('page'), create.click()]);
      await store.waitForLoadState();
      assert.equal(store.url(), 'https://apps.apple.com/app/id6774108938');
      assert.equal(referrer, '');
      assert.equal(await store.evaluate(() => window.opener === null), true);
      await store.close();
      assert.equal(page.url(), previous);
      await page.locator('#login-email').click();
      assert.equal(await page.locator('#create-account').isVisible(), false);
      assert.equal(calls.some(call => ['/oauth/email-code', '/oauth/terms', '/oauth/consent'].includes(call.path)), false);
      assert.deepEqual(errors, []);
    } finally { await context.close(); }
  }
});

test('connection management does not offer account creation or a plugin install', async () => {
  for (const expired of [false, true]) {
    const {context, page} = await openPage('?manage=1&id=' + requestId, {manage: true, expired});
    try {
      assert.equal(await page.locator('#create-account').isVisible(), false);
      assert.equal(await page.locator('#install-guide').isVisible(), false);
      if (expired) assert.ok(await page.getByRole('link', {name: 'Manage connected apps'}).isVisible());
      else assert.ok(await page.locator('#login-password').isVisible());
    } finally { await context.close(); }
  }
});
