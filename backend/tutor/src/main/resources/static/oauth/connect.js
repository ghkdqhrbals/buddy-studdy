'use strict';
const id = new URLSearchParams(location.search).get('id');
const hasValidRequest = !!id && /^[A-Za-z0-9_-]{43}$/.test(id);
const socialResult = new URLSearchParams(location.search).get('login_result') || '';
if (socialResult) {
  const clean = new URL(location.href);
  clean.searchParams.delete('login_result');
  history.replaceState(null, '', clean);
}
let manage = new URLSearchParams(location.search).get('manage') === '1';
let language = navigator.language.startsWith('ko') ? 'ko' : 'en';
let stage = 'choose';
let passwordMode = false;
let activeConnections = null;
let grantedScopes = new Set();
let clientName = 'ChatGPT';
function setSession(session) {
  clientName = session.clientName === 'Codex' ? 'Codex' : 'ChatGPT';
  grantedScopes = new Set(session.scopes);
}
let pendingTerms = [];
const message = document.getElementById('message');
const emailInput = document.getElementById('email');
const text = (ko, en) => language === 'ko' ? ko : en;
function translate() {
  document.documentElement.lang = language;
  const prefix = language === 'ko' ? '' : 'en/';
  const guide = document.getElementById('install-guide');
  guide.href = `https://ghkdqhrbals.github.io/buddy-studdy/${prefix}mcp.html`;
  guide.hidden = manage || stage !== 'entry';
  document.getElementById('create-account').hidden = manage || stage !== 'choose' || !hasValidRequest;
  document.getElementById('connection-notice').href = clientName === 'Codex'
    ? `https://ghkdqhrbals.github.io/buddy-studdy/${prefix}codex-connection-2026-12-24.html`
    : `https://ghkdqhrbals.github.io/buddy-studdy/${prefix}${grantedScopes.has('profile:read') ? 'chatgpt-profile-learning-2026-10-31.html' : grantedScopes.has('learning:write') || grantedScopes.has('learning:delete') ? 'chatgpt-learning-management-2026-10-21.html' : 'chatgpt-connection-2026-10-20.html'}`;
  document.getElementById('privacy').href = `https://ghkdqhrbals.github.io/buddy-studdy/${prefix}privacy.html`;
  document.querySelectorAll('[data-ko]').forEach(node => { node.textContent = node.dataset[language]; });
  document.querySelectorAll('[data-scope]').forEach(node => { node.hidden = !grantedScopes.has(node.dataset.scope); });
  document.getElementById('login-method').textContent = passwordMode ? text('인증번호로 로그인', 'Sign in with a code') : text('비밀번호로 로그인', 'Sign in with a password');
  document.getElementById('email-submit').textContent = passwordMode ? text('로그인', 'Sign in') : text('인증번호 받기', 'Send verification code');
  document.getElementById('language').textContent = language === 'ko' ? 'English' : '한국어';
  document.getElementById('permission-title').textContent = text(`${clientName}에 허용할 권한`, `Allow ${clientName} to`);
  document.getElementById('connection-duration').textContent = grantedScopes.has('offline_access')
    ? text('조회한 내용은 OpenAI로 전달됩니다. 연결은 최대 30일간 유지되며 언제든 해제할 수 있습니다.', 'OpenAI receives the requested content. You can disconnect at any time within 30 days.')
    : text('조회한 내용은 OpenAI로 전달됩니다. 연결은 최대 15분간 유지됩니다.', 'OpenAI receives the requested content. Access lasts up to 15 minutes.');
  const titles = {
    entry: text('로그인을 다시 시작하세요', 'Start a new sign-in'),
    choose: text(manage ? '연결 관리 로그인' : 'BuddyStudy 로그인', manage ? 'Manage connections' : 'Sign in to BuddyStudy'),
    email: passwordMode ? text('이메일·비밀번호 로그인', 'Email and password') : text('이메일 인증번호 로그인', 'Email verification code'),
    code: text('이메일을 확인하세요', 'Check your email'),
    terms: text('필수 약관 확인', 'Required terms'),
    consent: text(`${clientName}에 연결`, `Connect to ${clientName}`),
    connections: text('연결된 앱', 'Connected apps'),
  };
  const descriptions = {
    entry: text(manage ? '아래에서 연결 관리 로그인을 다시 시작해 주세요.' : 'ChatGPT나 Codex에서 BuddyStudy 연결을 다시 시작해 주세요.', manage ? 'Open connection management below to sign in again.' : 'Start a new BuddyStudy connection in ChatGPT or Codex.'),
    choose: !manage && clientName === 'Codex'
      ? text('이 기기의 Codex에서 연결을 요청했습니다.', 'Codex on this device requested a connection.')
      : text(manage ? '로그인하고 내 계정에 연결된 앱을 관리하세요.' : '계정에 로그인할 방법을 선택하세요.', manage ? 'Sign in to manage apps connected to your account.' : 'Choose how to sign in to your account.'),
    email: passwordMode ? text('이메일로 가입한 BuddyStudy 계정을 사용하세요.', 'Use the BuddyStudy account you created with email.') : text('BuddyStudy 계정 이메일로 인증번호를 보내드립니다.', 'Receive a verification code at your BuddyStudy account email.'),
    code: text(`${emailInput.value.trim()} 메일함을 확인하세요.`, `Enter the code sent to ${emailInput.value.trim()}.`),
    terms: text('동의한 내용은 BuddyStudy 계정에 저장됩니다.', 'Your choices are saved to your BuddyStudy account.'),
    consent: text(grantedScopes.has('learning:write') ? `${clientName}에서 내 학습을 이어갑니다.` : 'BuddyStudy 학습 기록을 공유합니다.', grantedScopes.has('learning:write') ? `Continue your learning in ${clientName}.` : 'Share your BuddyStudy learning records.'),
    connections: text('내 학습 기록에 접근할 수 있는 앱입니다.', 'Apps with access to your learning records.'),
  };
  document.getElementById('screen-title').textContent = titles[stage];
  document.getElementById('screen-description').textContent = descriptions[stage];
  message.textContent = '';
  if (stage === 'connections' && activeConnections !== null) renderConnections();
}
function setStage(next) {
  stage = next;
  document.querySelector('.page').dataset.stage = stage;
  document.getElementById('login-methods').hidden = stage !== 'choose';
  document.getElementById('login').hidden = !['choose', 'email', 'code'].includes(stage);
  document.getElementById('email-form').hidden = stage !== 'email';
  document.getElementById('code-form').hidden = stage !== 'code';
  document.getElementById('terms').hidden = stage !== 'terms';
  document.getElementById('consent').hidden = stage !== 'consent';
  document.getElementById('connections').hidden = stage !== 'connections';
  document.getElementById('connection-entry').hidden = stage !== 'entry';
  translate();
  if (stage === 'email') emailInput.focus();
  else if (stage === 'code') document.getElementById('code').focus();
  else document.getElementById('screen-title').focus();
}
document.getElementById('language').addEventListener('click', () => { language = language === 'ko' ? 'en' : 'ko'; translate(); });
translate();
async function request(path, body) {
  if (!hasValidRequest) throw new Error(text('사용 중인 앱에서 연결을 다시 시작해 주세요.', 'Restart the connection from your app.'));
  const response = await fetch(path, {method: 'POST', credentials: 'same-origin', headers: {'Content-Type': 'application/json', 'X-OAuth-Intent': 'connect'}, body: JSON.stringify({id, ...body})});
  if (response.status === 429) throw new Error(text('로그인 시도 한도에 도달했습니다. 한 시간 후에 연결을 다시 시작해 주세요.', 'Too many sign-in attempts. Start the connection again in an hour.'));
  if (!response.ok) throw new Error(text('요청이 만료되었습니다. 연결을 다시 시작해 주세요.', 'This request expired. Restart the connection.'));
  return response.json();
}
async function busy(action) {
  document.querySelectorAll('button').forEach(button => { button.disabled = true; });
  message.textContent = '';
  try { await action(); } catch (error) { message.textContent = error.message; }
  finally { document.querySelectorAll('button').forEach(button => { button.disabled = false; }); syncTermsButton(); }
}
function setPasswordMode(enabled) {
  passwordMode = enabled;
  document.getElementById('password-fields').hidden = !passwordMode;
  document.getElementById('password').required = passwordMode;
  document.getElementById('password').value = '';
  translate();
}
document.getElementById('login-method').addEventListener('click', () => setPasswordMode(!passwordMode));
async function signedIn(accountEmail = emailInput.value.trim().toLowerCase()) {
  document.getElementById('password').value = '';
  setSession(await request('/oauth/session', {}));
  document.getElementById('account-email').textContent = accountEmail;
  if (!manage) {
    pendingTerms = await request('/oauth/terms', {});
    if (pendingTerms.length) { renderTerms(); setStage('terms'); return; }
  }
  await finishSignIn();
}
async function finishSignIn() {
  setStage(manage ? 'connections' : 'consent');
  if (manage) await showConnections();
}
function renderTerms() {
  const list = document.getElementById('terms-list');
  list.replaceChildren();
  for (const term of pendingTerms) {
    const row = document.createElement('div'); row.className = 'terms-row';
    const label = document.createElement('label');
    const checkbox = document.createElement('input'); checkbox.type = 'checkbox'; checkbox.required = true; checkbox.dataset.code = term.code;
    checkbox.addEventListener('change', syncTermsButton);
    const title = document.createElement('span'); title.textContent = `${term.title} (${term.version})`;
    label.append(checkbox, title);
    const url = new URL(term.url);
    if (url.protocol !== 'https:') throw new Error(text('약관 주소를 확인할 수 없습니다.', 'The terms URL could not be verified.'));
    const link = document.createElement('a'); link.href = url.href; link.target = '_blank'; link.rel = 'noopener noreferrer'; link.textContent = text('전문 보기', 'Read terms');
    row.append(label, link); list.append(row);
  }
  syncTermsButton();
}
function syncTermsButton() {
  const boxes = [...document.querySelectorAll('#terms-list input[type=checkbox]')];
  document.getElementById('terms-agree').disabled = boxes.length === 0 || boxes.some(box => !box.checked);
}
document.getElementById('terms-form').addEventListener('submit', event => {
  event.preventDefault();
  busy(async () => {
    const boxes = [...document.querySelectorAll('#terms-list input[type=checkbox]')];
    if (!boxes.length || boxes.some(box => !box.checked)) return;
    const agreements = pendingTerms.map(term => ({code: term.code, version: term.version, contentHash: term.contentHash, agreed: true}));
    pendingTerms = await request('/oauth/terms/agree', {agreements});
    if (pendingTerms.length) { renderTerms(); return; }
    await finishSignIn();
  });
});
document.getElementById('terms-later').addEventListener('click', () => busy(async () => {
  if (manage) { await finishSignIn(); return; }
  const result = await request('/oauth/consent', {allow: false}); location.assign(result.redirect);
}));
document.getElementById('review-terms').addEventListener('click', () => busy(async () => {
  pendingTerms = await request('/oauth/terms', {});
  if (pendingTerms.length) { renderTerms(); setStage('terms'); }
  else message.textContent = text('필수 약관에 모두 동의한 상태입니다.', 'All required terms have been accepted.');
}));
document.getElementById('login-password').addEventListener('click', () => { setPasswordMode(true); setStage('email'); });
document.getElementById('login-email').addEventListener('click', () => { setPasswordMode(false); setStage('email'); });
document.getElementById('back-to-methods').addEventListener('click', () => setStage('choose'));
for (const provider of ['apple', 'google']) {
  document.getElementById(`login-${provider}`).addEventListener('click', () => busy(async () => {
    const result = await request('/oauth/social/start', {provider});
    location.assign(result.redirect);
  }));
}
async function initialize() {
  if (!hasValidRequest) { setStage('entry'); return; }
  await busy(async () => {
    const response = await fetch('/oauth/login-options', {credentials: 'same-origin'});
    if (!response.ok) throw new Error(text('로그인 정보를 불러오지 못했습니다. 새로고침해 주세요.', 'Could not load sign-in options. Refresh this page.'));
    const options = await response.json();
    for (const provider of ['apple', 'google']) document.getElementById(`login-${provider}`).hidden = !options.providers.includes(provider);
    let state;
    try {
      setSession(await request('/oauth/session', {}));
      state = await request('/oauth/login-state', {result: socialResult});
    } catch (error) {
      setStage('entry');
      throw error;
    }
    manage = state.managementOnly;
    translate();
    if (state.verified) {
      await signedIn(state.email || '');
    } else if (new URLSearchParams(location.search).has('login_error')) {
      message.textContent = text('로그인을 완료하지 못했습니다. BuddyStudy에 가입한 계정인지 확인하거나 다른 방법으로 로그인해 주세요.', 'Sign-in could not be completed. Use an existing BuddyStudy account or try another sign-in option.');
    }
  });
}
initialize();
document.getElementById('email-form').addEventListener('submit', event => {
  event.preventDefault();
  busy(async () => {
    if (passwordMode) {
      const password = document.getElementById('password').value;
      document.getElementById('password').value = '';
      const result = await request('/oauth/password', {email: emailInput.value, password});
      if (!result.verified) throw new Error(text('이메일과 비밀번호를 확인해 주세요.', 'Check your email and password.'));
      await signedIn();
      return;
    }
    const result = await request('/oauth/email-code', {email: emailInput.value});
    if (!result.sent) throw new Error(text('요청이 많습니다. 잠시 후 다시 시도해 주세요.', 'Too many requests. Try again later.'));
    setStage('code');
    message.textContent = text('가입된 이메일로만 발송됩니다. 10분 안에 입력해 주세요.', 'Codes are sent to existing accounts only. Enter within 10 minutes.');
  });
});
document.getElementById('change-email').addEventListener('click', () => {
  document.getElementById('code').value = '';
  setStage('email');
  emailInput.focus();
});
document.getElementById('code-form').addEventListener('submit', event => {
  event.preventDefault();
  busy(async () => {
    const result = await request('/oauth/verify', {code: document.getElementById('code').value});
    if (!result.verified) throw new Error(text('인증번호를 확인해 주세요. 최대 5회까지 입력할 수 있습니다.', 'Check your code. A maximum of five attempts is allowed.'));
    await signedIn();
  });
});
document.getElementById('change-account').addEventListener('click', () => busy(async () => {
  const result = await request('/oauth/restart', {});
  location.assign(result.redirect);
}));
for (const [button, allow] of [['allow', true], ['deny', false]]) {
  document.getElementById(button).addEventListener('click', () => busy(async () => {
    const result = await request('/oauth/consent', {allow});
    location.assign(result.redirect);
  }));
}
async function showConnections() {
  activeConnections = await request('/oauth/connections', {});
  renderConnections();
}
function renderConnections() {
  const list = document.getElementById('connection-list');
  list.replaceChildren();
  if (activeConnections.length === 0) {
    const empty = document.createElement('p');
    empty.className = 'hint';
    empty.textContent = text('연결된 앱이 없습니다.', 'No connected apps.');
    list.append(empty);
  }
  for (const connection of activeConnections) {
    const row = document.createElement('div');
    row.className = 'connection-row';
    const identity = document.createElement('div');
    const label = document.createElement('strong');
    label.textContent = connection.clientName || 'ChatGPT';
    const expiry = document.createElement('span');
    expiry.textContent = `${text('만료', 'Expires')} ${new Date(connection.expiresAt).toLocaleDateString(language)}`;
    identity.append(label, expiry);
    const revoke = document.createElement('button');
    revoke.className = 'text-button';
    revoke.type = 'button';
    revoke.textContent = text('연결 해제', 'Disconnect');
    revoke.addEventListener('click', () => busy(async () => {
      await request('/oauth/disconnect', {connectionId: connection.id});
      await showConnections();
      message.textContent = text('연결을 해제했습니다.', 'Disconnected.');
    }));
    row.append(identity, revoke);
    list.append(row);
  }
}
