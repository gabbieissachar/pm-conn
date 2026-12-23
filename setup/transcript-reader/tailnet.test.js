'use strict';

// Tests for opening the reader from the phone over Tailscale (tailnet.js, server.js, passcode.js).
// Run from the repo root: node --test setup/transcript-reader/tailnet.test.js
// The tailnet listener is bound to 127.0.0.1 on a second free port, so a test needs no Tailscale;
// the one test that binds the real Tailscale address skips itself when `tailscale ip -4` does not
// answer. Passcodes here are test values in temporary files, never the owner's.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const https = require('https');
const net = require('net');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { start, isTailnetAddress } = require('./server');
const tailnet = require('./tailnet');
const doctypes = require('./doctypes');
const { TOKEN_HEADER, TOKEN_META, TURNS_META, PHONE_TURNS } = require('./api');
const { createGuard } = require('../herdr-organizer/guard');
const { readMachine } = require('../node/machine');

const A = 'aaaaaaaa-1111-4111-8111-111111111111';
const PASSCODE = 'correct horse battery';
const PAGE = '/setup/transcript-reader/out/prototype.html';
// The phone's listeners send the phone to the lite page (the full page is the laptop's): what a signed-in phone loads is this.
const LITE = '/setup/transcript-reader/out/live/index.html';
const NAVIGATE = { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' };
// A file that stands in for a secret one. These tests make no file that is named like a login, a key or a secret (some security software takes such a file for an attack, even in a scratch folder): the
// names that really are on the secret list are tried as strings in doctypes.test.js, and here a name that starts with HELD is added to the same list for the length of this run, so the routes are
// tried against a file the reader treats as secret by its name without that name being one.
const HELD = 'held-back-';
doctypes.SECRET_NAMES.push(new RegExp('^' + HELD));

const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });
// This machine's Tailscale address, or '' when Tailscale does not answer, or when CONN_TEST_NO_TAILNET=1 says no test may bind the real address (a machine whose tailnet is switched off on purpose,
// or one shared with other people's work): the tests that would bind it skip themselves.
const realTailscaleAddress = () => {
  if (process.env.CONN_TEST_NO_TAILNET === '1') return '';
  try { return execFileSync('tailscale', ['ip', '-4'], { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'] }).split('\n')[0].trim(); } catch { return ''; }
};

// A fake Herdr with one idle Claude pane running session A.
function fakeHerdr() {
  const herdr = { calls: [] };
  const ok = (stdout) => ({ code: 0, stdout, stderr: '', timedOut: false, truncated: false });
  herdr.runner = async (file, args) => {
    herdr.calls.push({ file, args: args.slice() });
    if (file === 'herdr' && args[0] === 'session') return ok(JSON.stringify({ sessions: [{ name: 'work', default: false, running: true }] }));
    if (file === 'herdr' && args[2] === 'api' && args[3] === 'snapshot') {
      return ok(JSON.stringify({ result: { snapshot: { focused_pane_id: 'w1:p1', tabs: [], panes: [{ pane_id: 'w1:p1', tab_id: 'w1:t1', label: 'alpha', agent_status: 'idle', agent_session: { value: A } }] } } }));
    }
    if (file === 'herdr' && args[2] === 'pane' && args[3] === 'process-info') return ok(JSON.stringify({ result: { process_info: { foreground_processes: [{ pid: 1001, argv0: 'claude' }] } } }));
    if (file === 'herdr' && args[2] === 'agent') return ok('{}');
    if (file === 'python3') return ok('');
    return { code: 1, stdout: '', stderr: 'unexpected command', timedOut: false, truncated: false };
  };
  herdr.prompts = () => herdr.calls.filter((call) => call.args[2] === 'agent' && call.args[3] === 'prompt');
  return herdr;
}

// A reader server with its loopback listeners and, unless withTailnet is false, a tailnet listener.
// sharedPasscodeFile: another boot's passcode file, so this server shares its passcode and sessions (a restart, or a second server).
// phoneRoots: the folders the phone may browse (CONN_READER_PHONE_ROOTS). By default this server's own scratch folder, so the tests below that browse a folder in it have one to browse; '@default' is the
// audit's list (~/workspace and the Firstmate data folders of the scratch home, none of which exist). null leaves the setting out: the phone is not narrowed (phoneparity.test.js). readOnly: CONN_READER_PHONE_READONLY=1.
async function boot({ passcode = PASSCODE, withTailnet = true, sharedPasscodeFile = null, secure = null, board = null, phoneRoots = 'base', readOnly = false, env: extraEnv = {} } = {}) {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-tailnet-'));
  const homeDir = path.join(base, 'home');
  fs.mkdirSync(homeDir);
  const root = path.join(base, 'repo');
  const outDir = path.join(root, 'setup', 'transcript-reader', 'out');
  const projectsDir = path.join(base, 'projects');
  fs.mkdirSync(outDir, { recursive: true });
  fs.mkdirSync(path.join(projectsDir, '-Users-someone-home'), { recursive: true });
  fs.writeFileSync(path.join(outDir, 'prototype.html'), `<!doctype html><head>${TOKEN_META}<title>reader</title></head>page body`);
  fs.mkdirSync(path.join(outDir, 'live'), { recursive: true });
  fs.writeFileSync(path.join(outDir, 'live', 'index.html'), `<!doctype html><head>${TOKEN_META}${TURNS_META}<title>reader</title></head>lite page body`);
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), A + '\n');
  fs.writeFileSync(path.join(outDir, 'prototype.stamp'), String(Date.now() / 1000 + 3600));
  const log = path.join(projectsDir, '-Users-someone-home', A + '.jsonl');
  fs.writeFileSync(log, '{}\n');
  const old = new Date(Date.now() - 3600 * 1000);
  fs.utimesSync(log, old, old);
  const passcodeFile = sharedPasscodeFile || path.join(base, 'config', 'passcode.json');
  if (passcode && !sharedPasscodeFile) await tailnet.writePasscodeFile(passcodeFile, passcode);
  const herdr = fakeHerdr();
  const lines = [];
  let clock = Date.now();
  const port = await freePort();
  const tailnetPort = await freePort();
  const httpsPort = await freePort();
  // secure: { host, certFile, keyFile, recheckMs } turns the TLS listener on (certificate files made by makeCertificate).
  const server = await start({
    root, port, tailnet: withTailnet ? { ip: '127.0.0.1', port: tailnetPort, passcodeFile, ...(secure ? { https: { port: httpsPort, ...secure } } : {}) } : null,
    ...(board ? { board } : {}), log: (line) => lines.push(line), runner: herdr.runner, homeDir,
    env: { ...(phoneRoots ? { CONN_READER_PHONE_ROOTS: phoneRoots === 'base' ? fs.realpathSync(base) : phoneRoots } : {}), ...(readOnly ? { CONN_READER_PHONE_READONLY: '1' } : {}), ...extraEnv }, projectsDir, claudeSessionsDir: path.join(base, 'sessions'), pinsFile: path.join(base, 'config', 'pins.json'), now: () => clock, pause: async () => {},
  });

  const request = (target, { method = 'GET', path: urlPath, headers = {}, body }) => new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : (typeof body === 'string' ? body : JSON.stringify(body));
    const req = http.request({ host: '127.0.0.1', port: target, method, path: urlPath, headers: { ...headers, ...(payload !== undefined ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      let raw = '';
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => { let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw, json }); });
    });
    req.on('error', reject);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
  const loopback = { host: 'localhost:' + port, origin: 'http://localhost:' + port };
  const phone = { host: '127.0.0.1:' + tailnetPort, origin: 'http://127.0.0.1:' + tailnetPort };
  // Requests as the browser makes them, on the loopback listener and on the tailnet one.
  const onLoopback = (options) => request(port, { ...options, headers: { Host: loopback.host, ...options.headers } });
  const onTailnet = (options) => request(tailnetPort, { ...options, headers: { Host: phone.host, ...options.headers } });
  // Requests as a phone makes them to the TLS listener: the machine's name in Host, the scratch certificate trusted.
  const onHttps = (options) => new Promise((resolve, reject) => {
    const host = HOST;
    const payload = options.body === undefined ? undefined : JSON.stringify(options.body);
    const req = https.request({ host: '127.0.0.1', port: httpsPort, servername: host, rejectUnauthorized: false, agent: false, method: options.method || 'GET', path: options.path,
      headers: { Host: `${host}:${httpsPort}`, ...options.headers, ...(payload !== undefined ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      let raw = '';
      const cert = res.socket.getPeerCertificate();  // the scratch certificate is self-signed, so it is read, not verified
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => { let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw, json, cert }); });
    });
    req.on('error', reject);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
  const signIn = (passcodeText, extra = {}) => onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...extra }, body: { passcode: passcodeText, next: PAGE } });
  const cookieFrom = (response) => String(response.headers['set-cookie'] || '').split(';')[0];
  const signedIn = async () => { const response = await signIn(PASSCODE); assert.equal(response.status, 200); return cookieFrom(response); };
  return {
    base, root, outDir, homeDir, server, herdr, lines, passcodeFile, port, tailnetPort, httpsPort, loopback, phone, onLoopback, onTailnet, onHttps, signIn, cookieFrom, signedIn, request,
    tick: (ms) => { clock += ms; },
    close: () => { server.close(); },
  };
}

// A scratch self-signed certificate for <host> in <dir> (openssl), never a real one; null when openssl cannot make it.
function makeCertificate(dir, host, days = 2) {
  fs.mkdirSync(dir, { recursive: true });
  const certFile = path.join(dir, host + '.crt');
  const keyFile = path.join(dir, host + '.key');
  try {
    execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', keyFile, '-out', certFile, '-days', String(days), '-subj', '/CN=' + host, '-addext', 'subjectAltName=DNS:' + host], { stdio: 'ignore', timeout: 30000 });
  } catch { return null; }
  return { host, certFile, keyFile };
}

const tokenIn = (html) => (html.match(/<meta name="reader-token" content="([^"]*)">/) || [])[1];

// ---------------------------------------------------------------- loopback unchanged

test('loopback requests behave as before: no sign-in, the page carries the token, the API takes it, tailnet routes do not exist', async (t) => {
  const s = await boot();
  t.after(s.close);
  const page = await s.onLoopback({ path: PAGE, headers: NAVIGATE });
  assert.equal(page.status, 200);
  const token = tokenIn(page.raw);
  assert.match(token, /^[0-9a-f]{64}$/);
  assert.equal(page.headers['set-cookie'], undefined);
  const state = await s.onLoopback({ path: '/api/transcript-reader/state', headers: { [TOKEN_HEADER]: token } });
  assert.equal(state.status, 200);
  assert.equal((await s.onLoopback({ path: '/api/transcript-reader/state' })).status, 403, 'no token, no state');
  assert.equal((await s.onLoopback({ path: '/' })).status, 404, 'the root is still nothing on loopback');
  for (const route of ['/transcript-reader/signin', '/transcript-reader/signout']) assert.equal((await s.onLoopback({ path: route })).status, 404, route);
  // The tailnet address is not an allowed Host on a loopback listener, and a passcode is no use there.
  assert.equal((await s.request(s.port, { path: PAGE, headers: { Host: s.phone.host, ...NAVIGATE } })).status, 403);
  assert.equal((await s.request(s.port, { path: PAGE, headers: { Host: 'evil.example:' + s.port, ...NAVIGATE } })).status, 403);
});

test('a loopback server started without the tailnet switch has no tailnet routes at all', async (t) => {
  const s = await boot({ withTailnet: false });
  t.after(s.close);
  assert.equal(s.server.tailnet, null);
  assert.equal(s.server.tailnetError, null);
  assert.equal((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).status, 200);
});

// ------------------------------------------------------------- no session, no access

test('on the tailnet listener a request without a session gets the passcode page or 401, never the reader or its token', async (t) => {
  const s = await boot();
  t.after(s.close);
  for (const target of ['/', PAGE]) {
    const response = await s.onTailnet({ path: target, headers: NAVIGATE });
    assert.equal(response.status, 401, target);
    assert.match(response.headers['content-type'], /text\/html/);
    assert.match(response.raw, /type="password"/);
    assert.match(response.raw, /name="viewport"/);
    assert.ok(!response.raw.includes('page body'));
    assert.ok(!/reader-token/.test(response.raw));
    assert.equal(response.headers['cache-control'], 'no-store');
  }
  for (const target of ['/api/transcript-reader/state', '/api/transcript-reader/pins', '/setup/transcript-reader/out/hosted/index.json', '/nothing/here']) {
    const response = await s.onTailnet({ path: target });
    assert.equal(response.status, 401, target);
    assert.equal(response.json.code, 'sign_in_required');
  }
  const sent = await s.onTailnet({ method: 'POST', path: '/api/transcript-reader/send', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json' }, body: { session_id: A, text: 'hello' } });
  assert.equal(sent.status, 401);
  assert.equal(s.herdr.prompts().length, 0);
  const pinned = await s.onTailnet({ method: 'POST', path: '/api/transcript-reader/pins', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json' }, body: {} });
  assert.equal(pinned.status, 401);
});

test('a made-up or stale session cookie is no session', async (t) => {
  const s = await boot();
  t.after(s.close);
  for (const cookie of ['conn_session=nope', 'conn_session=', 'other=1', 'conn_session=' + 'a'.repeat(43)]) {
    assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).status, 401, cookie);
  }
});

test('the passcode page is phone-sized and carries no inline code the page\'s own policy does not allow', async (t) => {
  const s = await boot();
  t.after(s.close);
  const response = await s.onTailnet({ path: '/transcript-reader/signin', headers: NAVIGATE });
  assert.equal(response.status, 200);
  const csp = response.headers['content-security-policy'];
  const hash = (text) => `'sha256-${require('crypto').createHash('sha256').update(text).digest('base64')}'`;
  assert.ok(csp.includes(`script-src ${hash(response.raw.match(/<script>([\s\S]*?)<\/script>/)[1])}`), 'the script is allowed by its hash alone');
  assert.ok(csp.includes(`style-src ${hash(response.raw.match(/<style>([\s\S]*?)<\/style>/)[1])}`), 'the style is allowed by its hash alone');
  assert.match(csp, /frame-ancestors 'none'/);
  assert.match(response.raw, /font-size:16px/, '16px inputs keep iOS from zooming in');
});

// The passcode page's own script, run against a fake page. answer(url, init) says what the server
// returns for each request the script makes (a { status, body } where an object body is JSON, a function
// to throw or never answer); the helper hands back what the person sees and what the script did.
const reply = (status, body) => ({ status, body: typeof body === 'string' ? body : JSON.stringify(body) });
const settle = async () => { for (let i = 0; i < 12; i += 1) await new Promise((resolve) => setImmediate(resolve)); };

function openPage(page, { location = { pathname: '/', search: '', hash: '' }, answer }) {
  const script = page.match(/<script>([\s\S]*?)<\/script>/)[1];
  const moves = [];
  const requests = [];
  const timers = [];
  const elements = {};
  let submit;
  const element = (id) => elements[id] || (elements[id] = {
    id, value: 'correct horse battery', textContent: id === 'b' ? 'Open the reader' : '', disabled: false, removed: false,
    focus() { this.focused = true; }, remove() { this.removed = true; },
    addEventListener(name, fn) { if (name === 'submit') submit = fn; },
  });
  class FakeAbortController { constructor() { this.signal = { aborted: false }; } abort() { this.signal.aborted = true; } }
  const sandbox = {
    document: { getElementById: element },
    location: { ...location, replace: (to) => moves.push(['replace', to]), reload: () => moves.push(['reload']) },
    fetch: (url, init) => {
      requests.push({ url, init });
      return Promise.resolve(answer(url, init)).then((result) => {
        if (result instanceof Error) throw result;
        return { ok: result.status >= 200 && result.status < 300, status: result.status, text: async () => result.body };
      });
    },
    AbortController: FakeAbortController,
    setTimeout: (fn, ms) => { const timer = { fn, ms, cleared: false }; timers.push(timer); return timer; },
    clearTimeout: (timer) => { if (timer) timer.cleared = true; },
  };
  require('vm').runInNewContext(script, sandbox);
  const page_ = {
    moves, requests, timers, element,
    submit: async () => { submit({ preventDefault() {} }); await settle(); },
    message: () => element('m').textContent,
    // The timer that gives up on a request (10 s) or on a page that does not open (8 s) is the one still running.
    fire: async (ms) => { timers.filter((timer) => timer.ms === ms && !timer.cleared).forEach((timer) => timer.fn()); await settle(); },
  };
  return page_;
}

const SIGNED = reply(200, { status: 'ok', signed_in: true });
const signingIn = (next, check = SIGNED) => (url) => (url === '/transcript-reader/signin' ? reply(200, { status: 'ok', next }) : check);
const passcodePage = async (s) => (await s.onTailnet({ path: '/transcript-reader/signin', headers: NAVIGATE })).raw;

test('signing in on the very address that asked for it loads that page again, a fragment included', async (t) => {
  const s = await boot();
  t.after(s.close);
  const page = await passcodePage(s);
  // A reader page opened with #s=..., or the reload after a sign-out: replacing the location with itself
  // would only move within the page, so the phone would sit on the passcode page after a correct passcode.
  const from = async (location, next) => { const opened = openPage(page, { location, answer: signingIn(next) }); await opened.submit(); return opened.moves; };
  assert.deepEqual(await from({ pathname: PAGE, search: '', hash: '#s=aaaaaaaa' }, PAGE + '#s=aaaaaaaa'), [['reload']]);
  assert.deepEqual(await from({ pathname: '/', search: '', hash: '' }, '/'), [['reload']]);
  // From the sign-in page itself, the server's answer is "/", a different address, so it moves there.
  assert.deepEqual(await from({ pathname: '/transcript-reader/signin', search: '', hash: '' }, '/'), [['replace', '/']]);
});

test('the passcode page sends the passcode and, once accepted, asks whether the cookie came back before it moves on', async (t) => {
  const s = await boot();
  t.after(s.close);
  const opened = openPage(await passcodePage(s), { answer: signingIn('/') });
  await opened.submit();
  assert.equal(opened.requests.length, 2);
  const [signin, check] = opened.requests;
  assert.equal(signin.url, '/transcript-reader/signin');
  assert.equal(signin.init.method, 'POST');
  assert.equal(signin.init.credentials, 'same-origin');
  assert.deepEqual(JSON.parse(signin.init.body), { passcode: 'correct horse battery', next: '/' });
  assert.equal(check.url, '/transcript-reader/signin?check=1');
  assert.equal(check.init.credentials, 'same-origin');
  assert.equal(check.init.cache, 'no-store');
  assert.deepEqual(opened.moves, [['reload']]);
  assert.equal(opened.message(), '');
});

test('the button says it is checking while the reader answers, and a second tap meanwhile sends nothing', async (t) => {
  const s = await boot();
  t.after(s.close);
  let release;
  const opened = openPage(await passcodePage(s), { answer: (url) => (url === '/transcript-reader/signin' ? new Promise((resolve) => { release = () => resolve(reply(401, { status: 'error', code: 'wrong_passcode', retry_after: 0 })); }) : SIGNED) });
  await opened.submit();
  assert.equal(opened.element('b').disabled, true);
  assert.equal(opened.element('b').textContent, 'Checking...');
  await opened.submit();
  assert.equal(opened.requests.length, 1, 'the second submit while it checks is ignored');
  release();
  await settle();
  assert.equal(opened.element('b').disabled, false);
  assert.equal(opened.element('b').textContent, 'Open the reader', 'the label comes back');
});

// What the person reads for each answer the server, the guard or something in between can give.
const ANSWERS = [
  ['a wrong passcode', reply(401, { status: 'error', code: 'wrong_passcode', retry_after: 0 }), /^Wrong passcode\.$/, true],
  ['a wrong passcode that locks the address', reply(401, { status: 'error', code: 'wrong_passcode', retry_after: 30 }), /^Wrong passcode\..*locked for 30 seconds/, true],
  ['a try during a lock', reply(429, { status: 'error', code: 'throttled', retry_after: 12 }), /^Too many wrong passcodes\. Try again in 12 seconds\.$/, false],
  ['too many passcodes being checked at once', reply(429, { status: 'error', code: 'busy', retry_after: 2 }), /busy.*Try again in a moment/, false],
  ['no passcode set on the laptop', reply(503, { status: 'error', code: 'no_passcode' }), /^No passcode is set on the laptop\./, false],
  ['a request the reader could not read', reply(400, { status: 'error', code: 'bad_request' }), /could not read the request \(HTTP 400\)/, false],
  ['an unexpected error in the reader', reply(500, { status: 'error', code: 'internal' }), /unexpected error/, false],
  ['a Host the guard refuses', reply(403, 'Host not allowed for this endpoint'), /^The reader refused the request \(HTTP 403: Host not allowed for this endpoint\)\. Open this page at the exact address/, false],
  ['an Origin the guard refuses', reply(403, 'Origin not allowed for this endpoint'), /HTTP 403: Origin not allowed for this endpoint/, false],
  ['a missing Origin', reply(403, 'Origin header required'), /HTTP 403: Origin header required/, false],
  ['a cross-site request', reply(403, 'Cross-site request refused'), /HTTP 403: Cross-site request refused/, false],
  ['a body that is not JSON', reply(415, 'JSON body required'), /HTTP 415: JSON body required/, false],
  ['a method the guard refuses', reply(405, 'Method not allowed'), /HTTP 405: Method not allowed/, false],
  ['an error page from something in between', reply(502, '<html><body>Bad gateway</body></html>'), /^The reader gave an answer this page cannot read \(HTTP 502\)\./, false],
  ['a login page from a proxy that answers 200', reply(200, '<html>Sign in to the network</html>'), /cannot read \(HTTP 200\)/, false],
  ['a refusal that is a page, not text', reply(403, '<html>Blocked</html>'), /^The reader refused the request \(HTTP 403\)\./, false],
  ['an empty answer', reply(500, ''), /cannot read \(HTTP 500\)/, false],
  ['JSON that is not the reader\'s', reply(200, { hello: 'world' }), /cannot read \(HTTP 200\)/, false],
];

for (const [name, answer, expected, clears] of ANSWERS) {
  test(`the passcode page says what happened for ${name}`, async (t) => {
    const s = await boot();
    t.after(s.close);
    const opened = openPage(await passcodePage(s), { answer: () => answer });
    await opened.submit();
    assert.match(opened.message(), expected);
    assert.doesNotMatch(opened.message(), /</, 'a body from the network is never shown as markup');
    assert.deepEqual(opened.moves, [], 'it stays on the page');
    assert.equal(opened.element('b').disabled, false, 'the button works again');
    assert.equal(opened.element('b').textContent, 'Open the reader');
    assert.equal(opened.element('p').value, clears ? '' : 'correct horse battery', clears ? 'a wrong passcode is cleared' : 'anything else keeps what was typed, to try again');
    assert.equal(opened.requests.length, 1, 'no cookie check without a correct passcode');
  });
}

test('the passcode page says so when the reader cannot be reached, or does not answer within 10 seconds', async (t) => {
  const s = await boot();
  t.after(s.close);
  const page = await passcodePage(s);
  const down = openPage(page, { answer: () => new Error('Load failed') });
  await down.submit();
  assert.match(down.message(), /^Could not reach the reader\. Check that this phone is on the tailnet/);
  assert.equal(down.element('b').disabled, false);
  assert.equal(down.element('p').value, 'correct horse battery');

  // No answer at all: the request is given up after 10 s (and told to stop), the page does not sit "checking".
  const silent = openPage(page, { answer: () => new Promise(() => {}) });
  await silent.submit();
  assert.equal(silent.element('b').textContent, 'Checking...');
  assert.equal(silent.timers.filter((timer) => timer.ms === 10000).length, 1);
  assert.equal(silent.requests[0].init.signal.aborted, false);
  await silent.fire(10000);
  assert.match(silent.message(), /^The reader did not answer within 10 seconds\./);
  assert.equal(silent.requests[0].init.signal.aborted, true);
  assert.equal(silent.element('b').disabled, false);
  assert.equal(silent.element('b').textContent, 'Open the reader');

  // The check after a correct passcode is covered the same way.
  const checking = openPage(page, { answer: (url) => (url === '/transcript-reader/signin' ? reply(200, { status: 'ok', next: '/' }) : new Promise(() => {})) });
  await checking.submit();
  await checking.fire(10000);
  assert.match(checking.message(), /did not answer within 10 seconds/);
  assert.deepEqual(checking.moves, []);

  // A late answer after giving up changes nothing.
  let late;
  const slow = openPage(page, { answer: () => new Promise((resolve) => { late = () => resolve(reply(200, { status: 'ok', next: '/' })); }) });
  await slow.submit();
  await slow.fire(10000);
  late();
  await settle();
  assert.deepEqual(slow.moves, []);
  assert.equal(slow.requests.length, 1);
});

test('a correct passcode whose cookie did not come back is said plainly, not left as a page that asks again', async (t) => {
  const s = await boot();
  t.after(s.close);
  const page = await passcodePage(s);
  const notKept = openPage(page, { answer: signingIn('/', reply(200, { status: 'ok', signed_in: false })) });
  await notKept.submit();
  assert.match(notKept.message(), /^The passcode was right, but this browser did not keep the sign-in cookie/);
  assert.deepEqual(notKept.moves, []);
  assert.equal(notKept.element('b').disabled, false);
  // A check that is refused or unreadable says that instead.
  const refused = openPage(page, { answer: signingIn('/', reply(403, 'Host not allowed for this endpoint')) });
  await refused.submit();
  assert.match(refused.message(), /HTTP 403: Host not allowed for this endpoint/);
  assert.deepEqual(refused.moves, []);
});

test('after a correct passcode a page that does not open is said, and the button is back', async (t) => {
  const s = await boot();
  t.after(s.close);
  const opened = openPage(await passcodePage(s), { answer: signingIn('/') });
  await opened.submit();
  assert.deepEqual(opened.moves, [['reload']]);
  assert.equal(opened.element('b').textContent, 'Opening...');
  assert.equal(opened.message(), '');
  await opened.fire(8000);
  assert.match(opened.message(), /^You are signed in, but the reader did not open\. Reload this page\./);
  assert.equal(opened.element('b').disabled, false);
});

test('a page whose script cannot run says so, and the script takes that message away as its first act', async (t) => {
  const s = await boot();
  t.after(s.close);
  const page = await passcodePage(s);
  const fallback = page.match(/<p id="w"[^>]*>([^<]*)<\/p>/);
  assert.ok(fallback, 'a plain message sits in the page without any script');
  assert.match(fallback[1], /did not start.*JavaScript is turned off.*blocked its script.*reload/);
  assert.ok(page.indexOf('id="w"') < page.indexOf('<script>'), 'it is in the markup the browser shows before and without the script');
  const opened = openPage(page, { answer: () => reply(401, { status: 'error', code: 'wrong_passcode', retry_after: 0 }) });
  assert.equal(opened.element('w').removed, true, 'once the script runs the message is gone');
  const signedInPage = (await s.onTailnet({ path: '/transcript-reader/signin', headers: { ...NAVIGATE, Cookie: await s.signedIn() } })).raw;
  assert.doesNotMatch(signedInPage, /id="w"/, 'the signed-in page has no script and no passcode form');
});

test('GET /transcript-reader/signin?check=1 says whether the request carries a session, and the guard still applies', async (t) => {
  const s = await boot();
  t.after(s.close);
  const check = (headers = {}) => s.onTailnet({ path: '/transcript-reader/signin?check=1', headers: { 'Sec-Fetch-Site': 'same-origin', ...headers } });
  const none = await check();
  assert.equal(none.status, 200);
  assert.deepEqual(none.json, { status: 'ok', signed_in: false });
  assert.match(none.headers['content-type'], /application\/json/);
  assert.equal((await check({ Cookie: 'conn_session=nope' })).json.signed_in, false);
  const cookie = await s.signedIn();
  assert.deepEqual((await check({ Cookie: cookie })).json, { status: 'ok', signed_in: true });
  assert.equal((await check({ Host: 'evil.example:' + s.tailnetPort, Cookie: cookie })).status, 403);
  assert.equal((await check({ 'Sec-Fetch-Site': 'cross-site', Cookie: cookie })).status, 403);
  // Without ?check the same address is still the page.
  assert.match((await s.onTailnet({ path: '/transcript-reader/signin', headers: NAVIGATE })).raw, /<form id="f"/);
});

// ------------------------------------------------------------------- the sign-in record

test('every sign-in attempt is one log line with the client address and what came of it, and never the passcode', async (t) => {
  const s = await boot();
  t.after(s.close);
  const post = (body, headers = {}) => s.onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body });
  const last = () => s.lines[s.lines.length - 1];
  const shape = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z Tailnet: sign-in from (127\.0\.0\.1|::ffff:127\.0\.0\.1): (.+)$/;
  const outcome = () => { const match = last().match(shape); assert.ok(match, last()); return match[2]; };

  assert.equal((await s.signIn(PASSCODE)).status, 200);
  assert.equal(outcome(), 'ok');
  assert.equal((await s.signIn('wrong one 1')).status, 401);
  assert.equal(outcome(), 'wrong passcode');
  await s.signIn('wrong one 2');
  await s.signIn('wrong one 3');
  assert.equal(outcome(), 'wrong passcode, now locked for 30 s');
  assert.equal((await s.signIn(PASSCODE)).status, 429);
  assert.match(outcome(), /^refused, locked for (29|30) more s$/);
  s.tick(31 * 1000);
  assert.equal((await s.signIn(PASSCODE)).status, 200);
  assert.equal(outcome(), 'ok');

  await post('not json');
  assert.equal(outcome(), 'bad request (400)');
  await post({ passcode: 12345678 });
  assert.equal(outcome(), 'bad request (400, no passcode in it)');
  await post('x'.repeat(5000));
  assert.equal(outcome(), 'bad request (413)');

  // What the guard refuses is a sign-in attempt too: the phone's side of "nothing happens". Its line is the guard's own (one line per refusal, the
  // request's Host, Origin and Fetch-Metadata in it), not a second sign-in line.
  const refusal = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z Guard: refused POST \/transcript-reader\/signin on tailnet \((.+)\) from=(?:127\.0\.0\.1|::ffff:127\.0\.0\.1) host=\S+ origin=\S+ sec-fetch-site=\S+ sec-fetch-mode=\S+ sec-fetch-dest=\S+ sec-fetch-user=\S+ cookie=(?:yes|no) ua=\S+$/;
  const refused = () => { const match = last().match(refusal); assert.ok(match, last()); return match[1]; };
  assert.equal((await post({ passcode: PASSCODE }, { Origin: 'http://evil.example' })).status, 403);
  assert.equal(refused(), '403 Origin not allowed for this endpoint');
  assert.equal((await s.onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { 'Content-Type': 'application/json' }, body: { passcode: PASSCODE } })).status, 403);
  assert.equal(refused(), '403 Origin header required');
  assert.equal((await post({ passcode: PASSCODE }, { 'Sec-Fetch-Site': 'cross-site' })).status, 403);
  assert.equal(refused(), '403 Cross-site request refused');
  assert.equal((await post({ passcode: PASSCODE }, { Host: 'evil.example:' + s.tailnetPort })).status, 403);
  assert.equal(refused(), '403 Host not allowed for this endpoint');

  fs.renameSync(s.passcodeFile, s.passcodeFile + '.gone');
  assert.equal((await s.signIn(PASSCODE)).status, 503);
  assert.equal(outcome(), 'no passcode is set');

  assert.ok(s.lines.every((line) => shape.test(line) || refusal.test(line)), 'one line per attempt or refusal, all alike');
  assert.equal(s.lines.length, 14);
  const record = s.lines.join('\n');
  for (const secret of [PASSCODE, 'wrong one', 'xxxx']) assert.ok(!record.includes(secret), 'the record never holds a passcode: ' + secret);
});

test('a page request, a signed-in request and the cookie check add no sign-in line, except a check that finds no cookie', async (t) => {
  const s = await boot();
  t.after(s.close);
  const signInLines = () => s.lines.filter((line) => !/ Page load: /.test(line));  // a page load has its own line (below)
  const cookie = await s.signedIn();
  assert.equal(signInLines().length, 1);
  await s.onTailnet({ path: '/transcript-reader/signin', headers: NAVIGATE });
  await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  await s.onTailnet({ path: '/transcript-reader/signin?check=1', headers: { 'Sec-Fetch-Site': 'same-origin', Cookie: cookie } });
  assert.equal(signInLines().length, 1);
  // A phone that was told "ok" and then comes back without the cookie: the one thing the Mac's log could not show before.
  await s.onTailnet({ path: '/transcript-reader/signin?check=1', headers: { 'Sec-Fetch-Site': 'same-origin' } });
  assert.equal(signInLines().length, 2);
  assert.match(signInLines()[1], /Tailnet: sign-in from \S+: cookie check failed: the browser sent no valid session cookie right after a correct passcode$/);
});

// ------------------------------------------------------------ Host, Origin, Fetch-Metadata

test('the tailnet listener still refuses a wrong Host, Origin or Fetch-Metadata, signed in or not', async (t) => {
  const s = await boot();
  t.after(s.close);
  const cookie = await s.signedIn();
  for (const headers of [{ Host: 'evil.example:' + s.tailnetPort }, { Host: s.loopback.host }, { Host: '127.0.0.1:1' }]) {
    for (const withCookie of [false, true]) {
      const response = await s.request(s.tailnetPort, { path: LITE, headers: { ...NAVIGATE, ...headers, ...(withCookie ? { Cookie: cookie } : {}) } });
      assert.equal(response.status, 403, JSON.stringify(headers));
    }
  }
  const post = (headers) => s.onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { 'Content-Type': 'application/json', ...headers }, body: { passcode: PASSCODE } });
  assert.equal((await post({ Origin: 'https://evil.example' })).status, 403);
  assert.equal((await post({ Origin: s.loopback.origin })).status, 403, 'the loopback origin is not the tailnet listener\'s');
  assert.equal((await post({})).status, 403, 'a POST needs its Origin');
  assert.equal((await post({ Origin: s.phone.origin, 'Sec-Fetch-Site': 'cross-site' })).status, 403);
  assert.equal((await s.onTailnet({ path: '/api/transcript-reader/state', headers: { Cookie: cookie, 'Sec-Fetch-Site': 'cross-site' } })).status, 403);
  assert.equal((await s.onTailnet({ method: 'OPTIONS', path: '/api/transcript-reader/state', headers: { Cookie: cookie } })).status, 403);
  // Signed in, an API call with a wrong Origin on a POST is still refused.
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const badOrigin = await s.onTailnet({ method: 'POST', path: '/api/transcript-reader/send', headers: { Cookie: cookie, Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token }, body: { session_id: A, text: 'hello' } });
  assert.equal(badOrigin.status, 403);
  assert.equal(s.herdr.prompts().length, 0);
  assert.equal((await post({ Origin: s.phone.origin })).status, 200, 'and the right ones are accepted');
});

// ------------------------------------------------------------------------- passcode

test('a correct passcode sets an HttpOnly, SameSite=Strict session cookie and the page, the API and Send then work', async (t) => {
  const s = await boot();
  t.after(s.close);
  const signIn = await s.signIn(PASSCODE);
  assert.equal(signIn.status, 200);
  assert.equal(signIn.json.next, PAGE);
  const setCookie = signIn.headers['set-cookie'][0];
  assert.match(setCookie, /^conn_session=[A-Za-z0-9_-]{43};/);
  assert.match(setCookie, /; HttpOnly/);
  assert.match(setCookie, /; SameSite=Strict/);
  assert.match(setCookie, /; Path=\//);
  assert.match(setCookie, /; Max-Age=604800\b/, 'seven days: the session ends then, used or not');
  assert.ok(!signIn.raw.includes(PASSCODE));
  const cookie = s.cookieFrom(signIn);

  const root = await s.onTailnet({ path: '/', headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal(root.status, 302);
  assert.equal(root.headers.location, LITE, 'the front door of the phone is the lite page');
  const page = await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal(page.status, 200);
  assert.match(page.raw, /page body/);
  const token = tokenIn(page.raw);
  assert.match(token, /^[0-9a-f]{64}$/);

  const state = await s.onTailnet({ path: '/api/transcript-reader/state', headers: { Cookie: cookie, [TOKEN_HEADER]: token } });
  assert.equal(state.status, 200);
  // Send reaches the pane through the same checks as on loopback.
  const sent = await s.onTailnet({ method: 'POST', path: '/api/transcript-reader/send', headers: { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' }, body: { session_id: A, text: 'from the phone' } });
  assert.equal(sent.status, 200, sent.raw);
  assert.deepEqual(s.herdr.prompts().map((call) => call.args[5]), ['from the phone']);
  const pin = await s.onTailnet({ path: '/api/transcript-reader/pins', headers: { Cookie: cookie, [TOKEN_HEADER]: token } });
  assert.equal(pin.status, 200);
});

// Browsing a folder (the Documents view's Files > Folder) is the same on the phone as at the computer (the owner, 2026-11-21: the phone sees everything the Mac sees) except for what the
// security review of 2026-12-08 (M2) took away: the phone browses only an allowlist of roots (~/workspace and the Firstmate data folders by default; these tests give it their scratch folder with
// CONN_READER_PHONE_ROOTS), and never a dot file or dot folder, and never the reader's own out/ or the passcode files. Read only. What the phone still needs for it is what it needs for every route:
// the passcode's session, the page's token, and the tailnet address as Host and Origin.
const sha10 = (real) => require('crypto').createHash('sha1').update(real).digest('hex').slice(0, 10);
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64');

// A folder under the temp folder (the one place besides the home folder a file may be shown from), with what a listing has to tell apart.
function folderTree(base) {
  const docs = path.join(fs.realpathSync(base), 'docs');
  fs.mkdirSync(path.join(docs, 'sub'), { recursive: true });
  fs.mkdirSync(path.join(docs, '.dot-dir'), { recursive: true });
  fs.writeFileSync(path.join(docs, 'a.md'), '# A\n\nfrom the phone\n');
  fs.writeFileSync(path.join(docs, 'page.html'), '<!doctype html><title>page</title><p>a page</p>');
  fs.writeFileSync(path.join(docs, 'shot.png'), PNG);
  fs.writeFileSync(path.join(docs, 'notes.txt'), 'a plain text file, listed and shown as text');
  fs.writeFileSync(path.join(docs, '.hidden.md'), '# a dot file\n');
  fs.writeFileSync(path.join(docs, '.dot-dir', 'inner.md'), '# in a dot folder\n');
  fs.writeFileSync(path.join(docs, 'sub', 'deeper.md'), '# deeper\n');
  fs.symlinkSync('/etc', path.join(docs, 'out-link'));   // a link that leads out of the allowed folders
  return docs;
}

test('browsing a folder on the phone: signed in with the token, dir-list and dir-open answer what the computer is answered, file kinds and links alike but for dot names, and read only', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const cookie = await s.signedIn();
  const phonePage = await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  const phoneToken = tokenIn(phonePage.raw);
  const loopToken = tokenIn((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).raw);
  const phone = (command, payload) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: phoneToken, 'Sec-Fetch-Site': 'same-origin' }, body: payload });
  const loop = (command, payload) => s.onLoopback({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: loopToken }, body: payload });
  const before = fs.readdirSync(docs).sort();

  for (const folder of [docs, path.join(docs, 'sub')]) {
    const there = await loop('dir-list', { path: folder });
    const here = await phone('dir-list', { path: folder });
    assert.equal(here.status, 200, here.raw);
    assert.deepEqual(here.json, { ...there.json, entries: there.json.entries.filter((e) => !e.name.startsWith('.')) }, 'the phone is answered what the computer is, less the dot names: ' + folder);
  }
  const dotFolder = await phone('dir-list', { path: path.join(docs, '.dot-dir') });
  assert.deepEqual([dotFolder.status, dotFolder.json.code], [403, 'outside'], 'a dot folder is not opened on the phone');
  assert.equal((await loop('dir-list', { path: path.join(docs, '.dot-dir') })).status, 200, 'and it is at the computer');
  const listing = (await phone('dir-list', { path: docs })).json;
  const named = listing.entries.map((e) => e.name);
  assert.deepEqual(named.slice().sort(), ['a.md', 'notes.txt', 'page.html', 'shot.png', 'sub'], 'folders and every file but the dot names: no link out');
  assert.deepEqual(listing.entries.filter((e) => e.kind === 'dir').map((e) => e.name).sort(), ['sub'], 'the folders (no dot folder)');
  assert.equal(listing.parent, path.dirname(docs), 'and the way up, inside the allowed folders');
  assert.equal(listing.truncated, false);

  // A file of each kind: chosen, then opened as the open routes open one (the answer is the one the computer gets).
  const chosen = {};
  for (const [name, kind] of [['a.md', 'md'], ['page.html', 'html'], ['shot.png', 'image']]) {
    const file = path.join(docs, name);
    const picked = await phone('dir-open', { path: file });
    assert.equal(picked.status, 200, picked.raw);
    assert.equal(picked.json.id, sha10(file), 'the id the build gives the path');
    assert.equal(picked.json.kind, kind);
    assert.equal(picked.json.size, fs.statSync(file).size);
    const there = await loop('dir-open', { path: file });
    assert.deepEqual(picked.json, there.json, 'the same answer on both: ' + name);
    chosen[name] = picked.json;
  }
  const text = await phone('md-open', { id: chosen['a.md'].id });
  assert.equal(text.status, 200, text.raw);
  assert.equal(text.json.text, '# A\n\nfrom the phone\n');
  // A dot file is not chosen on the phone, and an id the computer chose for one opens nothing there.
  const dotted = await phone('dir-open', { path: path.join(docs, '.hidden.md') });
  assert.deepEqual([dotted.status, dotted.json.code], [403, 'outside']);
  const atComputer = await loop('dir-open', { path: path.join(docs, '.hidden.md') });
  assert.equal(atComputer.status, 200, 'the computer chooses it');
  const dottedOpen = await phone('md-open', { id: atComputer.json.id });
  assert.deepEqual([dottedOpen.status, dottedOpen.json.code], [403, 'outside']);
  assert.equal(dottedOpen.raw.includes('a dot file'), false);
  const page = await phone('html-open', { id: chosen['page.html'].id });
  assert.equal(page.status, 200, page.raw);
  const picture = await phone('image-open', { id: chosen['shot.png'].id });
  assert.equal(picture.status, 200, picture.raw);
  // The addresses those give are the viewer's: the sandboxed frame (and the picture) load them with no cookie, as for a listed file.
  const frame = (urlPath) => s.onTailnet({ path: urlPath, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'iframe' } });
  const shown = await frame(page.json.url);
  assert.equal(shown.status, 200);
  assert.match(shown.raw, /a page/);
  assert.match(shown.headers['content-security-policy'], /^sandbox allow-scripts;/);
  const drawn = await frame(picture.json.url);
  assert.equal(drawn.status, 200);
  assert.match(drawn.headers['content-type'], /^image\/png/);
  // An id nobody chose or listed opens nothing, on the phone as on the computer, and an id opens only as the kind of file it is.
  assert.equal((await phone('md-open', { id: sha10(path.join(docs, 'nothing-chose-this.md')) })).json.code, 'not_listed');
  assert.equal((await phone('html-open', { id: chosen['a.md'].id })).json.code, 'not_html');
  // Read only: the listings and the opens changed nothing on disk.
  assert.deepEqual(fs.readdirSync(docs).sort(), before);
  assert.equal(fs.readFileSync(path.join(docs, 'a.md'), 'utf8'), '# A\n\nfrom the phone\n');
});

test('browsing a folder on the phone keeps the limits: only the home folder and the temp folders, the size limits, and links that lead out are not followed', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const cookie = await s.signedIn();
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const phone = (command, payload) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' }, body: payload });
  const outside = [path.parse(docs).root, '/etc', path.join(docs, 'out-link')];
  for (const place of outside) {
    const refused = await phone('dir-list', { path: place });
    assert.equal(refused.status, 403, place);
    assert.equal(refused.json.code, 'outside', place);
  }
  const elsewhere = await phone('dir-open', { path: '/etc/hosts' });
  assert.equal(elsewhere.status, 403);
  assert.equal(elsewhere.json.code, 'outside');
  const text = await phone('dir-open', { path: path.join(docs, 'notes.txt') });
  assert.equal(text.status, 200, text.raw);
  assert.equal(text.json.kind, 'text', 'a text file opens as text, as it does at the computer');
  const read = await phone('text-open', { id: text.json.id });
  assert.equal(read.json.text, 'a plain text file, listed and shown as text');
  assert.equal((await phone('dir-list', { path: path.join(docs, 'a.md') })).json.code, 'gone', 'a file is not a folder');
  assert.equal((await phone('dir-list', { path: path.join(docs, 'no-such-folder') })).json.code, 'gone');
  assert.equal((await phone('dir-list', { path: 'docs' })).json.message, 'Invalid path.', 'a path is absolute');
  assert.equal((await phone('dir-list', { path: docs, id: 'x' })).status, 400, 'a request names nothing but a path');
  // A file replaced by a link out of the allowed folders after it was chosen is not opened.
  const file = path.join(docs, 'swap.md');
  fs.writeFileSync(file, '# swap\n');
  const picked = await phone('dir-open', { path: file });
  assert.equal(picked.status, 200, picked.raw);
  fs.unlinkSync(file);
  fs.symlinkSync('/etc/hosts', file);
  assert.notEqual((await phone('md-open', { id: picked.json.id })).status, 200);
});

test('code, text, notes and secrets on the phone: the answers are the computer\'s, and a file that may hold secrets is listed and never returned, with the sign-in or without', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const secret = 'a-private-line-that-must-never-reach-a-phone\n';
  const files = { 'run.py': 'print("from the phone")\n', 'Makefile': 'all:\n\techo hi\n', '.gitignore': 'node_modules\n', 'blob.dat': Buffer.from([0, 1, 2, 3]), '.dot-notes': secret, [HELD + 'one.txt']: secret, [HELD + 'two.json']: secret };
  for (const [name, content] of Object.entries(files)) fs.writeFileSync(path.join(docs, name), content);
  const cookie = await s.signedIn();
  const phonePage = await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  const phoneToken = tokenIn(phonePage.raw);
  const loopToken = tokenIn((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).raw);
  const phone = (command, payload) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: phoneToken, 'Sec-Fetch-Site': 'same-origin' }, body: payload });
  const loop = (command, payload) => s.onLoopback({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: loopToken }, body: payload });

  const listing = (await phone('dir-list', { path: docs })).json;
  assert.deepEqual(Object.fromEntries(listing.entries.map((e) => [e.name, e.kind])), {
    sub: 'dir', 'a.md': 'md', 'page.html': 'html', 'shot.png': 'image', 'notes.txt': 'text',
    'run.py': 'code', Makefile: 'code', 'blob.dat': 'binary', [HELD + 'one.txt']: 'secret', [HELD + 'two.json']: 'secret',
  }, 'every file but the dot names, a secret one listed as such');
  const atComputer = (await loop('dir-list', { path: docs })).json;
  assert.deepEqual(atComputer, { ...listing, entries: atComputer.entries }, 'the same as at the computer, but for its entries');
  assert.deepEqual(atComputer.entries.filter((e) => !e.name.startsWith('.')), listing.entries, 'which are the same less the dot names');
  assert.equal(atComputer.entries.find((e) => e.name === '.dot-notes').kind, 'text', 'the computer lists a dot file');
  for (const name of ['run.py', 'Makefile', 'blob.dat', HELD + 'one.txt', HELD + 'two.json']) {
    const file = path.join(docs, name);
    const chosen = await phone('dir-open', { path: file });
    assert.equal(chosen.status, 200, name + ' ' + chosen.raw);
    assert.deepEqual(chosen.json, (await loop('dir-open', { path: file })).json, 'dir-open is the same on both: ' + name);
    const read = await phone('text-open', { id: chosen.json.id });
    assert.deepEqual(read.json, (await loop('text-open', { id: chosen.json.id })).json, 'text-open is the same on both: ' + name);
    assert.equal(chosen.raw.includes('must-never-reach') || read.raw.includes('must-never-reach'), false, name + ': no secret reached the phone');
  }
  assert.deepEqual((await phone('text-open', { id: sha10(path.join(docs, 'run.py')) })).json.text, 'print("from the phone")\n');
  assert.equal((await phone('text-open', { id: sha10(path.join(docs, 'Makefile')) })).json.lang, 'makefile');
  assert.deepEqual([(await phone('text-open', { id: sha10(path.join(docs, 'blob.dat')) })).json.kind, (await phone('text-open', { id: sha10(path.join(docs, 'blob.dat')) })).json.why], ['note', 'binary']);
  for (const name of [HELD + 'one.txt', HELD + 'two.json']) {
    const read = (await phone('text-open', { id: sha10(path.join(docs, name)) })).json;
    assert.deepEqual([read.kind, read.why, read.text], ['note', 'secret', undefined], name);
  }
  // A dot file is not the phone's at all, a secret one or not: not chosen, and not read through an id the computer chose.
  for (const name of ['.dot-notes', '.gitignore']) {
    const file = path.join(docs, name);
    assert.deepEqual([(await phone('dir-open', { path: file })).status, (await phone('dir-open', { path: file })).json.code], [403, 'outside'], name);
    const chosen = await loop('dir-open', { path: file });
    assert.equal(chosen.status, 200, name);
    const read = await phone('text-open', { id: chosen.json.id });
    assert.deepEqual([read.status, read.json.code], [403, 'outside'], name);
    assert.equal(read.raw.includes('must-never-reach') || read.raw.includes('node_modules'), false, name + ': nothing of it reached the phone');
  }
  // The other routes refuse a file that may hold secrets, whatever its kind of name.
  fs.writeFileSync(path.join(docs, HELD + 'doc.md'), '# ' + secret);
  const md = await phone('dir-open', { path: path.join(docs, HELD + 'doc.md') });
  assert.deepEqual([md.json.kind, md.json.why], ['note', 'secret']);
  const refused = await phone('md-open', { id: md.json.id });
  assert.deepEqual([refused.status, refused.json.code], [403, 'secret']);
  assert.equal(refused.raw.includes('must-never-reach'), false);
  // Signed out, nothing of a file is told.
  await s.onTailnet({ path: '/transcript-reader/signout', headers: { Cookie: cookie } });
  const after = await phone('text-open', { id: sha10(path.join(docs, 'run.py')) });
  assert.equal(after.status, 401);
  assert.equal(after.raw.includes('from the phone'), false);
});

test('browsing a folder on the phone still needs the sign-in, the page\'s token and the tailnet address: without any of them nothing is listed, opened or named', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const cookie = await s.signedIn();
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const mine = new RegExp(docs.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  const post = (command, payload, headers) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body: payload });
  const textId = (await post('dir-open', { path: path.join(docs, 'notes.txt') }, { Cookie: cookie, [TOKEN_HEADER]: token })).json.id;
  for (const [command, payload] of [['dir-list', { path: docs }], ['dir-open', { path: path.join(docs, 'a.md') }], ['text-open', { id: textId }]]) {
    const unsigned = await post(command, payload, { [TOKEN_HEADER]: token });
    assert.equal(unsigned.status, 401, command + ': no session');
    assert.equal(unsigned.json.code, 'sign_in_required', command);
    const tokenless = await post(command, payload, { Cookie: cookie });
    assert.equal(tokenless.status, 403, command + ': no token');
    const wrongToken = await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: 'f'.repeat(64) });
    assert.equal(wrongToken.status, 403, command + ': a wrong token');
    const crossSite = await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'cross-site' });
    assert.equal(crossSite.status, 403, command + ': a request from another site');
    const otherOrigin = await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: token, Origin: 'http://evil.example' });
    assert.equal(otherOrigin.status, 403, command + ': another origin');
    const otherHost = await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: token, Host: s.loopback.host });
    assert.equal(otherHost.status, 403, command + ': another host');
    const notPost = await s.onTailnet({ path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' } });
    assert.notEqual(notPost.status, 200, command + ': POST only');
    for (const refused of [unsigned, tokenless, wrongToken, crossSite, otherOrigin, otherHost, notPost]) assert.doesNotMatch(refused.raw, mine, command + ': a refusal names nothing of the folder');
  }
  // And with all three, it answers.
  assert.equal((await post('dir-list', { path: docs }, { Cookie: cookie, [TOKEN_HEADER]: token })).status, 200);
  // A phone that signs out is back to the passcode.
  await s.onTailnet({ path: '/transcript-reader/signout', headers: { Cookie: cookie } });
  assert.equal((await post('dir-list', { path: docs }, { Cookie: cookie, [TOKEN_HEADER]: token })).status, 401, 'after signing out');
});

// The search box and the pinned folders of Files > Folder are the same on the phone as at the computer (the owner, 2026-12-04, and the phone is where a folder is
// hardest to reach): the same answers, the same limits (the home folder and the temp folders), names only so a secret file's contents are never sent, and one list of pins that the computer and the
// phone both read and change, because it is kept on the server.
test('searching and pinning folders on the phone: the answers the computer gets, names only, nothing outside the allowed folders, and one list of pins for both', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  fs.writeFileSync(path.join(docs, '.dot-notes'), 'a-private-line-that-must-never-be-sent\n');
  fs.writeFileSync(path.join(docs, HELD + 'creds.json'), '{"line":"a-private-line-that-must-never-be-sent"}\n');
  const cookie = await s.signedIn();
  const phoneToken = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const loopToken = tokenIn((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).raw);
  const phone = (command, payload) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: phoneToken, 'Sec-Fetch-Site': 'same-origin' }, body: payload });
  const loop = (command, payload) => s.onLoopback({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: loopToken }, body: payload });
  const phoneGet = (command) => s.onTailnet({ path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, [TOKEN_HEADER]: phoneToken, 'Sec-Fetch-Site': 'same-origin' } });
  const loopGet = (command) => s.onLoopback({ path: '/api/transcript-reader/' + command, headers: { [TOKEN_HEADER]: loopToken } });
  const stamp = async (get) => (await get('state')).json.stamps.folderpins;
  const before = fs.readdirSync(docs).sort();

  // Search: a folder, a file in a subfolder, a file that may hold secrets; the same answer on both.
  for (const [q, names] of [['deeper', ['deeper.md']], ['sub', ['sub']], ['held-back', [HELD + 'creds.json']], ['out-link', []], ['zzz-nothing', []]]) {
    const here = await phone('dir-find', { path: docs, q });
    const there = await loop('dir-find', { path: docs, q });
    assert.equal(here.status, 200, here.raw);
    assert.deepEqual(here.json, there.json, 'the phone is answered what the computer is: ' + q);
    assert.deepEqual(here.json.results.map((e) => e.name), names, q);
    assert.equal(here.raw.includes('must-never-be-sent'), false, q + ': names only, never what a file holds');
  }
  // Dot names are not searched on the phone: a dot folder is not entered and a dot file is not found, though the computer finds both.
  for (const [q, names] of [['inner', ['inner.md']], ['dot-notes', ['.dot-notes']], ['hidden', ['.hidden.md']], ['dot-dir', ['.dot-dir']]]) {
    const here = await phone('dir-find', { path: docs, q });
    assert.equal(here.status, 200, here.raw);
    assert.deepEqual(here.json.results, [], 'the phone finds no dot name: ' + q);
    assert.deepEqual((await loop('dir-find', { path: docs, q })).json.results.map((e) => e.name), names, 'the computer does: ' + q);
  }
  const found = (await phone('dir-find', { path: docs, q: 'deeper' })).json.results[0];
  assert.deepEqual([found.kind, found.where, found.path], ['md', 'sub', path.join(docs, 'sub', 'deeper.md')], 'a result says where it is');
  assert.deepEqual((await phone('dir-find', { path: docs, q: 'held-back' })).json.results.map((e) => [e.name, e.kind]), [[HELD + 'creds.json', 'secret']]);
  // A result is opened as any file in a folder is, and a secret one is a note.
  const picked = await phone('dir-open', { path: found.path });
  assert.equal(picked.status, 200, picked.raw);
  assert.deepEqual([picked.json.kind, picked.json.id], ['md', sha10(found.path)]);
  assert.deepEqual((await phone('dir-open', { path: path.join(docs, HELD + 'creds.json') })).json.why, 'secret');
  assert.equal((await phone('dir-find', { path: path.join(docs, '.dot-dir'), q: 'inner' })).status, 403, 'a search cannot start in a dot folder');
  // Only what the listing may show: nothing outside the home and temp folders, nothing through a link out.
  for (const place of ['/etc', path.join(docs, 'out-link')]) {
    const outside = await phone('dir-find', { path: place, q: 'host' });
    assert.equal(outside.status, 403, place);
    assert.equal(outside.json.code, 'outside');
  }
  assert.equal((await phone('dir-find', { path: docs, q: '' })).status, 400);
  assert.equal((await phone('dir-find', { path: docs, q: 'a', id: 'x' })).status, 400);

  // Pins: made at the phone, read at the computer and the other way, one file on the server.
  assert.deepEqual((await phoneGet('folder-pins')).json, { status: 'ok', rev: 0, pins: [] });
  assert.equal(await stamp(phoneGet), 0);
  const first = await phone('folder-pins', { op: 'add', path: path.join(docs, 'sub') });
  assert.equal(first.status, 200, first.raw);
  assert.deepEqual(first.json.pins.map((p) => [p.name, p.shown === path.join(docs, 'sub'), p.state]), [['sub', true, 'ok']]);
  const seen = await loopGet('folder-pins');
  assert.deepEqual(seen.json, (await phoneGet('folder-pins')).json, 'the computer reads what the phone pinned');
  assert.equal(await stamp(loopGet), 1, 'and its poll sees that the list changed (stamps.folderpins), so an open page reads it again');
  assert.equal(await stamp(phoneGet), 1);
  const second = await loop('folder-pins', { op: 'add', path: docs });
  assert.equal(second.status, 200, second.raw);
  assert.deepEqual((await phoneGet('folder-pins')).json.pins.map((p) => p.path), [path.join(docs, 'sub'), docs], 'the phone reads what the computer pinned, in the order they were made');
  assert.equal(await stamp(phoneGet), 2);
  const file = path.join(s.base, 'repo', 'setup', 'transcript-reader', 'out', 'folder-pins.json');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600, 'kept in a file only the owner reads');
  // The phone cannot pin what the listing would not show.
  for (const [place, status, code] of [['/etc', 403, 'outside'], [path.join(docs, 'out-link'), 403, 'outside'], [path.join(docs, 'a.md'), 404, 'gone'], [path.join(docs, 'no-such'), 404, 'gone']]) {
    const refused = await phone('folder-pins', { op: 'add', path: place });
    assert.deepEqual([refused.status, refused.json.code], [status, code], place);
  }
  assert.equal((await phoneGet('folder-pins')).json.pins.length, 2, 'none of those was kept');
  // A folder that was pinned and is gone says so at the phone, and the phone can remove it.
  fs.mkdirSync(path.join(docs, 'short-lived'));
  await phone('folder-pins', { op: 'add', path: path.join(docs, 'short-lived') });
  fs.rmdirSync(path.join(docs, 'short-lived'));
  const gone = (await phoneGet('folder-pins')).json.pins.find((p) => p.name === 'short-lived');
  assert.equal(gone.state, 'gone');
  const removed = await phone('folder-pins', { op: 'remove', path: gone.path });
  assert.equal(removed.status, 200, removed.raw);
  assert.deepEqual((await loopGet('folder-pins')).json.pins.map((p) => p.name), ['sub', path.basename(docs)]);
  assert.deepEqual((await phone('folder-pins', { op: 'remove', path: docs })).json.removed, { path: docs });
  assert.deepEqual((await loopGet('folder-pins')).json.pins.map((p) => p.name), ['sub'], 'and unpinned at the phone is unpinned at the computer');
  // Nothing was written in the folders searched or pinned.
  assert.deepEqual(fs.readdirSync(docs).sort(), before);
});

test('searching and pinning folders on the phone still needs the sign-in, the page\'s token and the tailnet address: without any of them nothing is searched, pinned or named', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const cookie = await s.signedIn();
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const mine = new RegExp(docs.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  const post = (command, payload, headers) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body: payload });
  const get = (headers) => s.onTailnet({ path: '/api/transcript-reader/folder-pins', headers: { 'Sec-Fetch-Site': 'same-origin', ...headers } });
  await post('folder-pins', { op: 'add', path: docs }, { Cookie: cookie, [TOKEN_HEADER]: token });
  for (const [command, payload] of [['dir-find', { path: docs, q: 'deeper' }], ['folder-pins', { op: 'add', path: path.join(docs, 'sub') }], ['folder-pins', { op: 'remove', path: docs }]]) {
    const label = command + ' ' + (payload.op || '');
    const unsigned = await post(command, payload, { [TOKEN_HEADER]: token });
    assert.equal(unsigned.status, 401, label + ': no session');
    assert.equal(unsigned.json.code, 'sign_in_required', label);
    assert.equal((await post(command, payload, { Cookie: cookie })).status, 403, label + ': no token');
    assert.equal((await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: 'f'.repeat(64) })).status, 403, label + ': a wrong token');
    assert.equal((await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'cross-site' })).status, 403, label + ': a request from another site');
    assert.equal((await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: token, Origin: 'http://evil.example' })).status, 403, label + ': another origin');
    assert.equal((await post(command, payload, { Cookie: cookie, [TOKEN_HEADER]: token, Host: s.loopback.host })).status, 403, label + ': another host');
  }
  const refused = [await get({ [TOKEN_HEADER]: token }), await get({ Cookie: cookie }), await get({ Cookie: cookie, [TOKEN_HEADER]: 'f'.repeat(64) }), await get({ Cookie: cookie, [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'cross-site' }), await get({ Cookie: cookie, [TOKEN_HEADER]: token, Host: s.loopback.host })];
  assert.deepEqual(refused.map((r) => r.status), [401, 403, 403, 403, 403], 'a read of the list is guarded the same way');
  for (const r of refused) assert.doesNotMatch(r.raw, mine, 'a refusal names no pinned folder');
  // With all three it answers, and the list is what was made (the refused changes made nothing).
  const ok = await get({ Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(ok.status, 200);
  assert.deepEqual(ok.json.pins.map((p) => p.path), [docs]);
  // A phone that signs out is back to the passcode, and sees no pin.
  await s.onTailnet({ path: '/transcript-reader/signout', headers: { Cookie: cookie } });
  const out = await get({ Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(out.status, 401, 'after signing out');
  assert.doesNotMatch(out.raw, mine);
  assert.equal((await post('dir-find', { path: docs, q: 'deeper' }, { Cookie: cookie, [TOKEN_HEADER]: token })).status, 401, 'nor a search');
});

// A photo for a message goes through the same lane as Send: the phone's passcode sign-in, then Host, Origin, Fetch-Metadata and the page's token.
test('photos over the tailnet: the upload needs the sign-in and then the token, and with both a photo is saved and Send names it', async (t) => {
  const s = await boot();
  t.after(s.close);
  const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]), Buffer.from('IHDR'), Buffer.from([0, 0, 0, 2, 0, 0, 0, 2, 8, 2, 0, 0, 0]), Buffer.alloc(16)]);
  const body = { name: 'from-the-phone.png', data: png.toString('base64') };
  const uploads = path.join(s.base, 'repo', 'setup', 'transcript-reader', 'out', 'uploads');
  const post = (command, extra, payload) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...extra }, body: payload });

  const unsigned = await post('upload', {}, body);
  assert.equal(unsigned.status, 401);
  assert.equal(unsigned.json.code, 'sign_in_required');
  assert.equal(fs.existsSync(uploads), false, 'nothing was saved for a phone that is not signed in');

  const cookie = await s.signedIn();
  const page = await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  const token = tokenIn(page.raw);
  const noToken = await post('upload', { Cookie: cookie }, body);
  assert.equal(noToken.status, 403, 'a session is not enough on its own');
  assert.equal(fs.existsSync(uploads), false);
  const badOrigin = await post('upload', { Cookie: cookie, [TOKEN_HEADER]: token, Origin: s.loopback.origin }, body);
  assert.equal(badOrigin.status, 403, 'the loopback address is not the phone\'s origin');
  assert.equal(fs.existsSync(uploads), false);

  const saved = await post('upload', { Cookie: cookie, [TOKEN_HEADER]: token }, body);
  assert.equal(saved.status, 200, saved.raw);
  assert.match(saved.json.id, /^[0-9a-f]{32}\.png$/);
  assert.equal(fs.statSync(path.join(uploads, saved.json.id)).mode & 0o777, 0o600);
  const sent = await post('send', { Cookie: cookie, [TOKEN_HEADER]: token }, { session_id: A, text: 'from the phone', images: [saved.json.id] });
  assert.equal(sent.status, 200, sent.raw);
  const typed = `from the phone\n\nAttached image: ${fs.realpathSync(uploads)}/${saved.json.id}`;
  assert.equal(sent.json.text, typed);
  assert.deepEqual(s.herdr.prompts().map((call) => call.args[5]), [typed]);
  // The photo is not on the tailnet's address as a file either, with the sign-in and the token or without.
  for (const headers of [{ Cookie: cookie, [TOKEN_HEADER]: token }, { Cookie: cookie }, {}]) {
    const direct = await s.onTailnet({ path: '/setup/transcript-reader/out/uploads/' + saved.json.id, headers: { ...NAVIGATE, ...headers } });
    assert.notEqual(direct.status, 200);
    assert.equal(direct.raw.includes('IHDR'), false);
  }
});

test('a session is not enough on its own: the API still needs the token, and the token is not enough without a session', async (t) => {
  const s = await boot();
  t.after(s.close);
  const cookie = await s.signedIn();
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  assert.equal((await s.onTailnet({ path: '/api/transcript-reader/state', headers: { Cookie: cookie } })).status, 403);
  assert.equal((await s.onTailnet({ path: '/api/transcript-reader/state', headers: { Cookie: cookie, [TOKEN_HEADER]: 'f'.repeat(64) } })).status, 403);
  assert.equal((await s.onTailnet({ path: '/api/transcript-reader/state', headers: { [TOKEN_HEADER]: token } })).status, 401);
  // Another browser tab opening a page as a script (not a navigation) gets no token, as on loopback.
  assert.equal((await s.onTailnet({ path: LITE, headers: { Cookie: cookie, 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' } })).status, 403);
});

test('an HTML file opens on the phone: the signed-in page gets the address, the sandboxed frame loads it with no cookie, and no one else gets in', async (t) => {
  const s = await boot();
  t.after(s.close);
  const sketch = path.join(s.base, 'sketch');
  fs.mkdirSync(sketch);
  fs.writeFileSync(path.join(sketch, 'region.html'), '<p>sketch</p><link rel="stylesheet" href="style.css">');
  fs.writeFileSync(path.join(sketch, 'style.css'), 'body{margin:0}');
  fs.writeFileSync(path.join(s.base, 'repo', 'setup', 'transcript-reader', 'out', 'html-files.json'), JSON.stringify({ aaaaaaaaaa: path.join(fs.realpathSync(sketch), 'region.html') }));
  const cookie = await s.signedIn();
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const open = (headers) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/html-open', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body: { id: 'aaaaaaaaaa' } });
  assert.equal((await open({ [TOKEN_HEADER]: token })).status, 401, 'opening a file needs the session');
  assert.equal((await open({ Cookie: cookie })).status, 403, 'and the token');
  const opened = await open({ Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(opened.status, 200, opened.raw);
  // What the sandboxed frame sends: the navigation from the page carries the cookie, but the files it loads are cross-site and carry none.
  const frame = (urlPath, headers = {}) => s.onTailnet({ path: urlPath, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'script', ...headers } });
  const shown = await frame(opened.json.url);
  assert.equal(shown.status, 200);
  assert.match(shown.raw, /sketch/);
  assert.match(shown.headers['content-security-policy'], /^sandbox allow-scripts;/);
  assert.equal(shown.headers['set-cookie'], undefined, 'the viewer does not renew or set a session');
  assert.equal((await frame(opened.json.url.replace('region.html', 'style.css'))).status, 200);
  // The exception is for the viewer's address alone, and the Host check still holds.
  assert.equal((await frame('/api/transcript-reader/state', { [TOKEN_HEADER]: token })).status, 403, 'the API, cross-site and without a session');
  assert.equal((await frame(PAGE)).status, 403);
  assert.equal((await frame(opened.json.url, { Host: s.loopback.host })).status, 403, 'another host');
  assert.equal((await frame(opened.json.url, { Origin: 'http://evil.example' })).status, 403);
  assert.equal((await frame(opened.json.url.replace(/html\/[^/]+\//, 'html/' + 'x'.repeat(22) + '/'))).status, 404, 'a key that was never given');
  assert.equal((await s.onTailnet({ method: 'POST', path: opened.json.url, headers: { Origin: s.phone.origin, 'Content-Type': 'application/json' }, body: {} })).status, 401, 'a POST to it needs the session like any other');
  // Another device on the tailnet without the key gets the passcode page or nothing, never the file.
  assert.equal((await s.onTailnet({ path: '/api/transcript-reader/html/', headers: NAVIGATE })).status, 404);
});

test('wrong passcodes are throttled per client address with a growing lock, and a lock holds even for the right passcode', async (t) => {
  const s = await boot();
  t.after(s.close);
  assert.equal((await s.signIn('wrong one 1')).status, 401);
  assert.equal((await s.signIn('wrong one 2')).status, 401);
  const third = await s.signIn('wrong one 3');
  assert.equal(third.status, 401);
  assert.equal(third.json.retry_after, 30, 'the third wrong try locks the address for 30 s');
  const locked = await s.signIn(PASSCODE);
  assert.equal(locked.status, 429);
  assert.equal(locked.json.code, 'throttled');
  assert.ok(Number(locked.headers['retry-after']) > 0 && Number(locked.headers['retry-after']) <= 30);
  assert.equal(locked.headers['set-cookie'], undefined);
  s.tick(31 * 1000);
  const fourth = await s.signIn('wrong one 4');
  assert.equal(fourth.status, 401);
  assert.equal(fourth.json.retry_after, 60, 'the next lock is twice as long');
  s.tick(61 * 1000);
  const ok = await s.signIn(PASSCODE);
  assert.equal(ok.status, 200, 'the right passcode works once the lock is over');
  // And the count starts again after a success.
  assert.equal((await s.signIn('wrong again 1')).status, 401);
  assert.equal((await s.signIn('wrong again 2')).status, 401);
});

test('wrong passcodes sent all at once cannot beat the lock', async (t) => {
  const s = await boot();
  t.after(s.close);
  const answers = await Promise.all(Array.from({ length: 12 }, (_, i) => s.signIn('wrong burst ' + i)));
  const statuses = answers.map((answer) => answer.status);
  assert.ok(statuses.filter((status) => status === 401).length <= 3, statuses.join());
  assert.ok(statuses.every((status) => status === 401 || status === 429), statuses.join());
  assert.equal((await s.signIn(PASSCODE)).status, 429);
});

test('a malformed sign-in is refused without a session', async (t) => {
  const s = await boot();
  t.after(s.close);
  const post = (body, headers = {}) => s.onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', ...headers }, body });
  assert.equal((await post('not json')).status, 400);
  assert.equal((await post({ passcode: 12345678 })).status, 400);
  assert.equal((await post({})).status, 400);
  assert.equal((await post('x'.repeat(5000))).status, 413);
  assert.equal((await s.onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: s.phone.origin, 'Content-Type': 'text/plain' }, body: 'passcode=x' })).status, 415);
  assert.equal((await post({ passcode: '' })).status, 401);
  assert.equal((await post({ passcode: 'x'.repeat(300) })).status, 401);
});

test('the page after sign-in goes only to a path on the same origin', () => {
  assert.equal(tailnet.safeNext(PAGE), PAGE);
  assert.equal(tailnet.safeNext(PAGE + '?a=1#b'), PAGE + '?a=1#b');
  for (const bad of ['//evil.example/x', '/\\evil.example', 'https://evil.example', 'javascript:alert(1)', '', undefined, 5, '/a b', '/transcript-reader/signin', '/transcript-reader/signout', '/' + 'a'.repeat(3000)]) {
    assert.equal(tailnet.safeNext(bad), '/', String(bad));
  }
});

// ------------------------------------------------------------------------ sessions

test('sign-out ends the session, and a restart, a new passcode or a removed passcode file signs the phone out', async (t) => {
  const s = await boot();
  t.after(s.close);
  const cookie = await s.signedIn();
  const open = () => s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal((await open()).status, 200);
  const signedInPage = await s.onTailnet({ path: '/transcript-reader/signin', headers: { ...NAVIGATE, Cookie: cookie } });
  assert.match(signedInPage.raw, /Sign out/);

  // A new passcode ends every session made under the old one.
  await tailnet.writePasscodeFile(s.passcodeFile, 'a brand new passcode');
  assert.equal((await open()).status, 401);
  assert.equal((await s.signIn(PASSCODE)).status, 401, 'the old passcode no longer works');
  const second = await s.signIn('a brand new passcode');
  assert.equal(second.status, 200);
  const fresh = s.cookieFrom(second);
  const openFresh = () => s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: fresh } });
  assert.equal((await openFresh()).status, 200);

  const out = await s.onTailnet({ path: '/transcript-reader/signout', headers: { ...NAVIGATE, Cookie: fresh } });
  assert.equal(out.status, 303);
  assert.equal(out.headers.location, '/transcript-reader/signin');
  assert.match(out.headers['set-cookie'][0], /^conn_session=;.*Max-Age=0/);
  assert.equal((await openFresh()).status, 401);

  // Removing the file shuts the address off for everyone, signed in or not.
  const third = await s.signIn('a brand new passcode');
  assert.equal(third.status, 200);
  fs.renameSync(s.passcodeFile, s.passcodeFile + '.gone');
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: s.cookieFrom(third) } })).status, 401);
  assert.equal((await s.signIn('a brand new passcode')).status, 503);
});

test('a session survives a restart, is known only to servers sharing the passcode file, and ends with a sign-out; its limits (7 days from the sign-in, 30 idle) are the next tests\'', async (t) => {
  const s = await boot();
  t.after(s.close);
  const cookie = await s.signedIn();
  const open = (c = cookie) => s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: c } });
  const day = 24 * 3600 * 1000;
  s.tick(3 * day);
  assert.equal((await open()).status, 200);
  s.tick(3 * day);
  const renewed = await open();
  assert.equal(renewed.status, 200, 'used again 3 days on, 6 days after the sign-in');
  const left = Number((renewed.headers['set-cookie'][0].match(/Max-Age=(\d+)/) || [])[1]);
  assert.ok(left > 85000 && left <= 86400, `its cookie is renewed, but only for the day that is left of the 7 (${left} s)`);
  s.tick(2 * day);
  assert.equal((await open()).status, 401, '7 days after the sign-in, used or not');

  // A restart (a new server over the same passcode file) keeps the phone signed in...
  const fresh = await s.signedIn();
  const restarted = await boot({ sharedPasscodeFile: s.passcodeFile });
  t.after(restarted.close);
  assert.equal((await restarted.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: fresh } })).status, 200, 'a restart keeps the session');
  // ...and so does a second server on the same file, while a server with another passcode file never heard of it.
  const other = await boot();
  t.after(other.close);
  assert.equal((await other.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: fresh } })).status, 401, 'a cookie from a server with another passcode file is no session');
  // A sign-out on one server ends the session on the other.
  await s.onTailnet({ path: '/transcript-reader/signout', headers: { ...NAVIGATE, Cookie: fresh } });
  assert.equal((await restarted.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: fresh } })).status, 401, 'signed out everywhere that shares the file');
});

test('sessions are one owner-only file each beside the passcode file, named by a hash, holding no token or passcode', async (t) => {
  const s = await boot();
  t.after(s.close);
  const cookie = await s.signedIn();
  const token = cookie.split('=')[1];
  const dir = s.passcodeFile + '.sessions';
  assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
  const names = fs.readdirSync(dir);
  assert.equal(names.length, 1);
  assert.match(names[0], /^[0-9a-f]{64}$/);
  assert.equal(fs.statSync(path.join(dir, names[0])).mode & 0o777, 0o600);
  const text = fs.readFileSync(path.join(dir, names[0]), 'utf8');
  assert.equal(text.includes(token), false, 'the token itself is not stored');
  assert.equal(names[0].includes(token), false);
  const record = fs.readFileSync(s.passcodeFile, 'utf8');
  assert.equal(text.includes(JSON.parse(record).hash), false, 'nor the passcode hash');
  // no more than 20 live sessions: the oldest goes first
  for (let i = 0; i < 25; i += 1) { s.tick(1000); await s.signIn(PASSCODE); }
  assert.ok(fs.readdirSync(dir).length <= 20);
});

// ----------------------------------------------------------- the listener itself

test('no passcode set means no tailnet listener, and the reason is reported', async (t) => {
  const s = await boot({ passcode: null });
  t.after(s.close);
  assert.equal(s.server.tailnet, null);
  assert.match(s.server.tailnetError, /no passcode is set/);
  await assert.rejects(s.request(s.tailnetPort, { path: LITE, headers: { Host: s.phone.host } }), { code: 'ECONNREFUSED' });
  assert.equal((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).status, 200, 'loopback serves as usual');
});

test('an address that cannot be bound leaves loopback serving and says so', async (t) => {
  const taken = await freePort();
  const holder = net.createServer().listen(taken, '127.0.0.1');
  await new Promise((resolve) => holder.once('listening', resolve));
  t.after(() => holder.close());
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-tailnet-'));
  const passcodeFile = path.join(base, 'passcode.json');
  await tailnet.writePasscodeFile(passcodeFile, PASSCODE);
  const root = path.join(base, 'repo');
  fs.mkdirSync(path.join(root, 'setup', 'transcript-reader', 'out'), { recursive: true });
  const server = await start({ root, port: await freePort(), tailnet: { ip: '127.0.0.1', port: taken, passcodeFile }, env: {}, pinsFile: path.join(base, 'pins.json') });
  t.after(() => server.close());
  assert.equal(server.tailnet, null);
  assert.match(server.tailnetError, /could not be bound \(EADDRINUSE\)/);
});

test('the tailnet listener binds one given IPv4 address, never every interface', async () => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-tailnet-'));
  for (const ip of ['0.0.0.0', '::', '', '::1', 'localhost', undefined]) {
    assert.throws(() => start({ root: base, port: 1, tailnet: { ip, passcodeFile: path.join(base, 'p') } }), /one IPv4 address/, String(ip));
  }
  assert.equal(isTailnetAddress('100.88.77.50'), true);
  for (const ip of ['0.0.0.0', '127.0.0.1', '192.168.1.5', '100.63.255.255', '100.128.0.0', '100.88.77', '100.88.77.256', '100.088.77.50', '::1', '']) assert.equal(isTailnetAddress(ip), false, ip);
  const real = realTailscaleAddress();
  if (real) assert.equal(isTailnetAddress(real), true, 'tailscale ip -4 answers inside 100.64.0.0/10');
});

test('with Tailscale up, the real Tailscale address serves the sign-in and the page, and only that address', async (t) => {
  // A shared machine opens no listener on its Tailscale address, not even for a test.
  if (readMachine().tier === 'shared') { t.skip('this machine is shared: nothing here binds its Tailscale address, even for a test'); return; }
  const ip = realTailscaleAddress();
  if (!isTailnetAddress(ip)) { t.skip(process.env.CONN_TEST_NO_TAILNET === '1' ? 'CONN_TEST_NO_TAILNET=1: no listener is bound on the real Tailscale address' : 'Tailscale does not answer on this machine'); return; }
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-tailnet-'));
  const passcodeFile = path.join(base, 'passcode.json');
  await tailnet.writePasscodeFile(passcodeFile, PASSCODE);
  const root = path.join(base, 'repo');
  const outDir = path.join(root, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(outDir, { recursive: true });
  fs.writeFileSync(path.join(outDir, 'prototype.html'), `<!doctype html><head>${TOKEN_META}</head>page body`);
  fs.mkdirSync(path.join(outDir, 'live'), { recursive: true });
  fs.writeFileSync(path.join(outDir, 'live', 'index.html'), `<!doctype html><head>${TOKEN_META}${TURNS_META}</head>lite page body`);
  const port = await freePort();
  const lines = [];
  const server = await start({ root, port, tailnet: { ip, passcodeFile }, env: {}, pinsFile: path.join(base, 'pins.json'), log: (line) => lines.push(line) });
  t.after(() => server.close());
  assert.deepEqual(server.tailnet, { ip, port });
  const request = (options) => new Promise((resolve, reject) => {
    const payload = options.body && JSON.stringify(options.body);
    const req = http.request({ host: ip, port, method: options.method || 'GET', path: options.path, headers: { Host: `${ip}:${port}`, ...options.headers, ...(payload ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      let raw = '';
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, raw }));
    });
    req.on('error', reject);
    req.end(payload);
  });
  assert.equal((await request({ path: LITE, headers: NAVIGATE })).status, 401);
  const signIn = await request({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: `http://${ip}:${port}`, 'Content-Type': 'application/json' }, body: { passcode: PASSCODE, next: PAGE } });
  assert.equal(signIn.status, 200);
  assert.equal(lines.length, 2, 'the page load that was asked for the passcode, then the sign-in');
  assert.match(lines[0], /Page load: GET \S+ on tailnet from=\S+ sec-fetch-site=none signed-in=no /);
  assert.match(lines[1], new RegExp(`Tailnet: sign-in from (::ffff:)?${ip.replace(/\./g, '\\.')}: ok$`), 'the record names the address the request came from');
  const page = await request({ path: LITE, headers: { ...NAVIGATE, Cookie: signIn.headers['set-cookie'][0].split(';')[0] } });
  assert.equal(page.status, 200);
  assert.match(page.raw, /page body/);
  // The listeners are exactly loopback and that one address.
  const listening = execFileSync('lsof', ['-nP', '-a', '-p', String(process.pid), '-iTCP:' + port, '-sTCP:LISTEN', '-Fn'], { encoding: 'utf8' }).split('\n').filter((line) => line.startsWith('n')).sort();
  const allowed = [`n${ip}:${port}`, `n127.0.0.1:${port}`, `n[::1]:${port}`];
  assert.ok(listening.every((line) => allowed.includes(line)), listening.join());
  assert.ok(listening.includes(`n${ip}:${port}`) && listening.includes(`n127.0.0.1:${port}`), listening.join());
});

// ---------------------------------------------------------------- the passcode file

test('the passcode file holds only a salted scrypt hash, owner-only, with no default passcode', async () => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-passcode-'));
  const file = path.join(base, 'out', 'passcode.json');
  const umask = process.umask(0o022);
  try {
    await tailnet.writePasscodeFile(file, PASSCODE);
    assert.equal(fs.statSync(file).mode & 0o777, 0o600);
    const raw = fs.readFileSync(file, 'utf8');
    assert.ok(!raw.includes(PASSCODE));
    const record = tailnet.parseRecord(raw);
    assert.equal(record.alg, 'scrypt');
    assert.ok(record.N >= 2 ** 14);
    assert.equal(Buffer.from(record.salt, 'base64').length, 16);
    assert.equal(await tailnet.passcodeMatches(record, PASSCODE), true);
    assert.equal(await tailnet.passcodeMatches(record, PASSCODE + ' '), false);
    // The same passcode hashed again gets another salt, so the two files differ.
    await tailnet.writePasscodeFile(file + '.2', PASSCODE);
    assert.notEqual(fs.readFileSync(file + '.2', 'utf8'), raw);
    assert.deepEqual(fs.readdirSync(path.dirname(file)).sort(), ['passcode.json', 'passcode.json.2'], 'no temporary file is left behind');
  } finally { process.umask(umask); }
  await assert.rejects(tailnet.writePasscodeFile(path.join(base, 'short.json'), 'short'), /at least 8/);
  assert.ok(!fs.existsSync(path.join(base, 'short.json')));
  for (const bad of ['', 'not json', '{}', JSON.stringify({ v: 1, alg: 'scrypt', N: 3, r: 8, p: 1, keylen: 32, salt: 'AA==', hash: 'AA==' }), JSON.stringify({ v: 2 })]) assert.equal(tailnet.parseRecord(bad), null, bad);
});

test('passcode.js refuses to take the passcode from anything but a terminal, and writes nothing', () => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-passcode-'));
  const file = path.join(base, 'passcode.json');
  const { spawnSync } = require('child_process');
  const result = spawnSync('node', [path.join(__dirname, 'passcode.js'), file], { input: PASSCODE + '\n' + PASSCODE + '\n', encoding: 'utf8' });
  assert.equal(result.status, 2);
  assert.match(result.stderr, /terminal/);
  assert.ok(!fs.existsSync(file));
  assert.ok(!(result.stdout + result.stderr).includes(PASSCODE));
});

// ------------------------------------------------------------------- the shared guard

test('the shared guard accepts only the hosts it is given, and loopback when none are given', () => {
  const request = (host, origin) => ({ method: 'GET', headers: { host, ...(origin ? { origin } : {}) } });
  const dflt = createGuard({ port: 9000 });
  for (const host of ['localhost', '127.0.0.1', '[::1]']) assert.equal(dflt.check(request(host + ':9000', 'http://' + host + ':9000'), { requireToken: false }).ok, true, host);
  assert.equal(dflt.check(request('100.88.77.50:9000'), { requireToken: false }).ok, false);
  const phone = createGuard({ port: 9000, hosts: ['100.88.77.50'] });
  assert.equal(phone.check(request('100.88.77.50:9000', 'http://100.88.77.50:9000'), { requireToken: false }).ok, true);
  for (const host of ['localhost:9000', '127.0.0.1:9000', '100.88.77.50:9001', '100.88.77.51:9000']) assert.equal(phone.check(request(host), { requireToken: false }).ok, false, host);
  assert.equal(phone.check(request('100.88.77.50:9000', 'http://localhost:9000'), { requireToken: false }).ok, false);
  assert.throws(() => createGuard({ port: 9000, hosts: [] }), /at least one host/);
});

test('the shared guard lets a cross-site GET through only when asked, and still checks Host and Origin', () => {
  const guard = createGuard({ port: 9000 });
  const get = (headers) => ({ method: 'GET', headers: { host: 'localhost:9000', ...headers } });
  const loose = { requireToken: false, crossSite: true };
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site' }), { requireToken: false }).ok, false, 'refused by default');
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site' }), loose).ok, true);
  assert.equal(guard.check(get({ 'sec-fetch-site': 'same-site' }), loose).ok, true);
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site', host: 'evil.example:9000' }), loose).ok, false);
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site', origin: 'http://evil.example' }), loose).ok, false);
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site', origin: 'null' }), loose).ok, false);
  assert.equal(guard.check({ method: 'POST', headers: { host: 'localhost:9000', origin: 'http://localhost:9000', 'content-type': 'application/json', 'sec-fetch-site': 'cross-site' } }, loose).ok, false, 'never for a POST');
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site' }), { crossSite: true }).ok, false, 'the token is still required unless waived');
});

// ---------------------------------------------------------------- HTTPS on the tailnet address

const HOST = 'reader-test.example.ts.net';
async function bootSecure(t, extra = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-cert-'));
  const cert = makeCertificate(dir, HOST);
  if (!cert) { t.skip('openssl cannot make a scratch certificate here'); return null; }
  const s = await boot({ secure: { ...cert, ...extra } });
  t.after(s.close);
  return { ...s, cert, dir };
}
const SECURE_ORIGIN = (s) => `https://${HOST}:${s.httpsPort}`;
const signInSecure = (s, passcode = PASSCODE, headers = {}) => s.onHttps({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: SECURE_ORIGIN(s), 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body: { passcode, next: PAGE } });

test('the TLS listener serves the Tailscale name with the certificate it was given, beside the plain listener', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  assert.deepEqual(s.server.tailnet.https.host, HOST);
  assert.equal(s.server.tailnet.https.port, s.httpsPort);
  assert.equal(s.server.httpsError, null);
  assert.ok(s.server.tailnet.https.expires > Date.now() / 1000);
  const page = await s.onHttps({ path: LITE, headers: NAVIGATE });
  assert.equal(page.status, 401, 'the passcode page, over TLS');
  assert.match(page.raw, /Passcode/);
  assert.equal(page.cert.subject.CN, HOST);
  // The plain tailnet listener keeps working until the owner switches.
  assert.equal((await s.onTailnet({ path: LITE, headers: NAVIGATE })).status, 401);
  const plainCookie = await s.signedIn();
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: plainCookie } })).status, 200);
});

test('the passcode gate holds on the TLS listener: no session, no page, no API, no probing', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  for (const [urlPath, headers] of [[PAGE, NAVIGATE], ['/', NAVIGATE], ['/setup/transcript-reader/out/hosted/index.html', NAVIGATE], ['/setup/transcript-reader/out/bucket/index.json.enc', {}],
    ['/api/transcript-reader/state', {}], ['/api/transcript-reader/queue', {}], ['/api/transcript-reader/pins', {}], ['/api/transcript-reader/html-open', {}], ['/anything/else', {}]]) {
    const response = await s.onHttps({ path: urlPath, headers });
    assert.equal(response.status, 401, urlPath);
    assert.ok(!/reader-token|content="[0-9a-f]{64}"/.test(response.raw), 'no token to anyone signed out: ' + urlPath);
  }
  for (const stale of ['conn_session=AAAA', 'conn_session=' + 'A'.repeat(43)]) {
    assert.equal((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: stale } })).status, 401);
  }
  assert.equal(s.herdr.prompts().length, 0);
  // A wrong passcode is refused and counted like on the plain listener.
  const wrong = await signInSecure(s, 'wrong passcode here');
  assert.equal(wrong.status, 401);
  assert.equal(wrong.json.code, 'wrong_passcode');
  assert.ok(!(wrong.headers['set-cookie'] || []).length);
});

test('a correct passcode over TLS sets a Secure session cookie, and the page, the API and Send then work', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const signIn = await signInSecure(s);
  assert.equal(signIn.status, 200, signIn.raw);
  const setCookie = signIn.headers['set-cookie'][0];
  assert.match(setCookie, /^conn_session=[A-Za-z0-9_-]{43};/);
  assert.match(setCookie, /; HttpOnly/);
  assert.match(setCookie, /; SameSite=Strict/);
  assert.match(setCookie, /; Secure/);
  const cookie = setCookie.split(';')[0];
  const page = await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal(page.status, 200);
  const token = tokenIn(page.raw);
  assert.match(token, /^[0-9a-f]{64}$/);
  assert.equal((await s.onHttps({ path: '/api/transcript-reader/state', headers: { Cookie: cookie, [TOKEN_HEADER]: token } })).status, 200);
  assert.equal((await s.onHttps({ path: '/api/transcript-reader/state', headers: { Cookie: cookie } })).status, 403, 'the session alone is not enough');
  const sent = await s.onHttps({ method: 'POST', path: '/api/transcript-reader/send', headers: { Cookie: cookie, Origin: SECURE_ORIGIN(s), 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' }, body: { session_id: A, text: 'over TLS' } });
  assert.equal(sent.status, 200, sent.raw);
  assert.deepEqual(s.herdr.prompts().map((call) => call.args[5]), ['over TLS']);
  // The plain listener's cookie has no Secure flag, as before.
  assert.ok(!/Secure/.test((await signIn_plain(s)).headers['set-cookie'][0]));
});
const signIn_plain = (s) => s.signIn(PASSCODE);

// The phone's TLS address is one rule with the plain one: browsing a folder answers there too, to a signed-in page with the token, and not otherwise.
test('browsing a folder over TLS: signed in with the token the phone is answered what the computer is, and without either it is refused', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const docs = folderTree(s.base);
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  const token = tokenIn((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const secure = (command, payload, headers) => s.onHttps({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: SECURE_ORIGIN(s), 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body: payload });
  const loopToken = tokenIn((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).raw);
  const there = await s.onLoopback({ method: 'POST', path: '/api/transcript-reader/dir-list', headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: loopToken }, body: { path: docs } });
  const here = await secure('dir-list', { path: docs }, { Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(here.status, 200, here.raw);
  assert.deepEqual(here.json, { ...there.json, entries: there.json.entries.filter((e) => !e.name.startsWith('.')) }, 'the computer\'s answer, less the dot names the phone is not shown');
  const picked = await secure('dir-open', { path: path.join(docs, 'a.md') }, { Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(picked.status, 200, picked.raw);
  assert.equal((await secure('md-open', { id: picked.json.id }, { Cookie: cookie, [TOKEN_HEADER]: token })).json.text, '# A\n\nfrom the phone\n');
  assert.equal((await secure('dir-list', { path: docs }, { [TOKEN_HEADER]: token })).status, 401, 'no session');
  assert.equal((await secure('dir-list', { path: docs }, { Cookie: cookie })).status, 403, 'no token');
});

// The same on the phone's TLS address: the search and the pins answer there to a signed-in page with the token, and not otherwise.
test('searching and pinning folders over TLS: signed in with the token the phone is answered what the computer is, and without either it is refused', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const docs = folderTree(s.base);
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  const token = tokenIn((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const secure = (command, payload, headers) => s.onHttps({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: SECURE_ORIGIN(s), 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body: payload });
  const loopToken = tokenIn((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).raw);
  const there = await s.onLoopback({ method: 'POST', path: '/api/transcript-reader/dir-find', headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: loopToken }, body: { path: docs, q: 'deeper' } });
  const here = await secure('dir-find', { path: docs, q: 'deeper' }, { Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(here.status, 200, here.raw);
  assert.deepEqual(here.json, there.json);
  assert.deepEqual(here.json.results.map((e) => e.name), ['deeper.md']);
  const pinned = await secure('folder-pins', { op: 'add', path: path.join(docs, 'sub') }, { Cookie: cookie, [TOKEN_HEADER]: token });
  assert.equal(pinned.status, 200, pinned.raw);
  const read = await s.onLoopback({ path: '/api/transcript-reader/folder-pins', headers: { [TOKEN_HEADER]: loopToken } });
  assert.deepEqual(read.json.pins.map((p) => p.name), ['sub'], 'the computer reads what the TLS phone pinned');
  assert.equal((await secure('dir-find', { path: docs, q: 'deeper' }, { [TOKEN_HEADER]: token })).status, 401, 'no session');
  assert.equal((await secure('dir-find', { path: docs, q: 'deeper' }, { Cookie: cookie })).status, 403, 'no token');
  assert.equal((await secure('folder-pins', { op: 'remove', path: path.join(docs, 'sub') }, { Cookie: cookie })).status, 403, 'no token for a change');
  assert.equal((await s.onHttps({ path: '/api/transcript-reader/folder-pins', headers: { [TOKEN_HEADER]: token } })).status, 401, 'no session for a read');
});

test('the TLS listener refuses another Host, a plain-http Origin and Fetch-Metadata cross-site, signed in or not', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  for (const headers of [{ Host: `127.0.0.1:${s.httpsPort}` }, { Host: `evil.example:${s.httpsPort}` }, { Host: HOST }, { Host: s.phone.host }, { Host: s.loopback.host }]) {
    for (const withCookie of [false, true]) {
      assert.equal((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, ...headers, ...(withCookie ? { Cookie: cookie } : {}) } })).status, 403, JSON.stringify(headers));
    }
  }
  const post = (headers) => s.onHttps({ method: 'POST', path: '/transcript-reader/signin', headers: { 'Content-Type': 'application/json', ...headers }, body: { passcode: PASSCODE } });
  assert.equal((await post({ Origin: `http://${HOST}:${s.httpsPort}` })).status, 403, 'an http origin is not the TLS listener\'s');
  assert.equal((await post({ Origin: s.phone.origin })).status, 403, 'the plain listener\'s origin is not the TLS listener\'s');
  assert.equal((await post({})).status, 403);
  assert.equal((await post({ Origin: SECURE_ORIGIN(s), 'Sec-Fetch-Site': 'cross-site' })).status, 403);
  assert.equal((await post({ Origin: SECURE_ORIGIN(s) })).status, 200);
  // And the plain listener does not take the TLS name.
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Host: `${HOST}:${s.tailnetPort}` } })).status, 403);
});

test('a sign-out over TLS ends the session, and a new passcode signs the TLS device out too', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  assert.equal((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).status, 200);
  const out = await s.onHttps({ path: '/transcript-reader/signout', headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal(out.status, 303);
  assert.match(out.headers['set-cookie'][0], /Max-Age=0.*Secure/);
  assert.equal((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).status, 401);
  const again = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  await tailnet.writePasscodeFile(s.passcodeFile, 'another passcode entirely');
  assert.equal((await s.onHttps({ path: LITE, headers: { ...NAVIGATE, Cookie: again } })).status, 401);
});

test('a missing, mismatched, unreadable or expired certificate leaves the plain listener serving and gives one plain reason', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-cert-'));
  const good = makeCertificate(dir, HOST);
  const other = makeCertificate(path.join(dir, 'other'), 'someone-else.example.ts.net');
  if (!good || !other) { t.skip('openssl cannot make a scratch certificate here'); return; }
  const expired = makeCertificate(path.join(dir, 'expired'), HOST, 0);
  const cases = [
    ['missing', { host: HOST, certFile: path.join(dir, 'none.crt'), keyFile: path.join(dir, 'none.key') }, /certificate is not there/],
    ['another name', { host: HOST, certFile: other.certFile, keyFile: other.keyFile }, /not for reader-test\.example\.ts\.net/],
    ['key of another certificate', { host: HOST, certFile: good.certFile, keyFile: other.keyFile }, /cannot be read/],
    ['no machine name', { host: '', certFile: good.certFile, keyFile: good.keyFile }, /no Tailscale name/],
    ['an address, not a name', { host: '100.88.77.50', certFile: good.certFile, keyFile: good.keyFile }, /no Tailscale name/],
  ];
  if (expired) cases.push(['expired', { host: HOST, certFile: expired.certFile, keyFile: expired.keyFile }, /expired/]);
  for (const [name, secure, reason] of cases) {
    const s = await boot({ secure });
    t.after(s.close);
    assert.match(s.server.httpsError, reason, name);
    assert.equal(s.server.tailnet.https, undefined, name);
    assert.equal((await s.onTailnet({ path: LITE, headers: NAVIGATE })).status, 401, name + ': the plain listener serves as before');
    await assert.rejects(s.onHttps({ path: LITE, headers: NAVIGATE }), { code: 'ECONNREFUSED' }, name);
  }
});

test('a TLS port that cannot be bound is said, and the plain listener keeps serving', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-cert-'));
  const cert = makeCertificate(dir, HOST);
  if (!cert) { t.skip('openssl cannot make a scratch certificate here'); return; }
  const taken = await freePort();
  const holder = net.createServer().listen(taken, '127.0.0.1');
  await new Promise((resolve) => holder.once('listening', resolve));
  t.after(() => holder.close());
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-tailnet-'));
  const passcodeFile = path.join(base, 'passcode.json');
  await tailnet.writePasscodeFile(passcodeFile, PASSCODE);
  const root = path.join(base, 'repo');
  fs.mkdirSync(path.join(root, 'setup', 'transcript-reader', 'out'), { recursive: true });
  const server = await start({ root, port: await freePort(), tailnet: { ip: '127.0.0.1', port: await freePort(), passcodeFile, https: { ...cert, port: taken } }, env: {}, pinsFile: path.join(base, 'pins.json') });
  t.after(() => server.close());
  assert.ok(server.tailnet, 'the plain listener is up');
  assert.equal(server.tailnet.https, undefined);
  assert.match(server.httpsError, /could not be bound \(EADDRINUSE\)/);
});

test('no passcode set means no TLS listener either, with the same reason', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-cert-'));
  const cert = makeCertificate(dir, HOST);
  if (!cert) { t.skip('openssl cannot make a scratch certificate here'); return; }
  const s = await boot({ passcode: null, secure: cert });
  t.after(s.close);
  assert.equal(s.server.tailnet, null);
  assert.match(s.server.httpsError, /no passcode is set/);
  await assert.rejects(s.onHttps({ path: LITE, headers: NAVIGATE }), { code: 'ECONNREFUSED' });
});

test('a renewed certificate is served without a restart', async (t) => {
  const s = await bootSecure(t, { recheckMs: 50 });
  if (!s) return;
  const first = (await s.onHttps({ path: LITE, headers: NAVIGATE })).cert.serialNumber;
  await new Promise((resolve) => setTimeout(resolve, 1200));  // file times have a coarse step on some systems
  const renewed = makeCertificate(s.dir, HOST, 3);
  fs.utimesSync(renewed.certFile, new Date(), new Date());
  fs.utimesSync(renewed.keyFile, new Date(), new Date());
  let second = first;
  for (let i = 0; i < 40 && second === first; i += 1) {
    await new Promise((resolve) => setTimeout(resolve, 100));
    second = (await s.onHttps({ path: LITE, headers: NAVIGATE })).cert.serialNumber;
  }
  assert.notEqual(second, first, 'the listener took the new certificate');
});

// ---------------------------------------------------- the offline copy's files on the TLS address

test('the offline copy\'s worker, manifest and icons are served over TLS only to a signed-in phone, with their own types', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const outDir = path.join(s.base, 'repo', 'setup', 'transcript-reader', 'out');
  for (const folder of ['bucket', 'hosted']) {
    fs.mkdirSync(path.join(outDir, folder), { recursive: true });
    fs.writeFileSync(path.join(outDir, folder, 'sw.js'), '// worker');
    fs.writeFileSync(path.join(outDir, folder, 'manifest.webmanifest'), '{"name":"x"}');
    fs.writeFileSync(path.join(outDir, folder, 'icon-180.png'), 'png-bytes');
    fs.writeFileSync(path.join(outDir, folder, 'secret.txt'), 'not served');
  }
  const SAME = { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'same-origin', 'Sec-Fetch-Dest': 'serviceworker' };
  const base = '/setup/transcript-reader/out/bucket/';
  assert.equal((await s.onHttps({ path: base + 'sw.js', headers: SAME })).status, 401, 'no session, no worker');
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  const worker = await s.onHttps({ path: base + 'sw.js', headers: { ...SAME, Cookie: cookie } });
  assert.equal(worker.status, 200);
  assert.match(worker.headers['content-type'], /^text\/javascript/);
  assert.equal(worker.raw, '// worker');
  assert.equal((await s.onHttps({ path: base + 'manifest.webmanifest', headers: { ...SAME, 'Sec-Fetch-Dest': 'manifest', Cookie: cookie } })).headers['content-type'].split(';')[0], 'application/manifest+json');
  assert.equal((await s.onHttps({ path: '/setup/transcript-reader/out/hosted/icon-180.png', headers: { ...SAME, 'Sec-Fetch-Dest': 'image', Cookie: cookie } })).headers['content-type'], 'image/png');
  const other = await s.onHttps({ path: base + 'secret.txt', headers: { ...SAME, Cookie: cookie } });
  assert.ok([403, 404].includes(other.status) && !other.raw.includes('not served'), 'only those files');
  assert.equal((await s.onHttps({ path: base + 'sw.js', headers: { ...SAME, 'Sec-Fetch-Site': 'cross-site', Cookie: cookie } })).status, 403);
  assert.equal((await s.onHttps({ path: base + 'sw.js', headers: { ...SAME, Host: `evil.example:${s.httpsPort}`, Cookie: cookie } })).status, 403);
});

test('a shell page opens in a tab as before, and the page itself may fetch it for its cache only with the token it holds', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const outDir = path.join(s.base, 'repo', 'setup', 'transcript-reader', 'out', 'bucket');
  fs.mkdirSync(outDir, { recursive: true });
  for (const name of ['index.html', 'sheet.html']) fs.writeFileSync(path.join(outDir, name), `<!doctype html><head>${TOKEN_META}</head>${name}`);
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  const shell = '/setup/transcript-reader/out/bucket/index.html';
  const tab = await s.onHttps({ path: shell, headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal(tab.status, 200);
  const token = tokenIn(tab.raw);
  const FETCH = { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' };
  assert.equal((await s.onHttps({ path: shell, headers: { ...FETCH, Cookie: cookie } })).status, 403, 'a script\'s fetch with no token gets nothing');
  assert.equal((await s.onHttps({ path: shell, headers: { ...FETCH, Cookie: cookie, [TOKEN_HEADER]: 'f'.repeat(64) } })).status, 403, 'nor with a wrong one');
  const own = await s.onHttps({ path: '/setup/transcript-reader/out/bucket/sheet.html', headers: { ...FETCH, Cookie: cookie, [TOKEN_HEADER]: token } });
  assert.equal(own.status, 200);
  assert.equal(tokenIn(own.raw), token, 'the page gets the token it already held, nothing new');
  assert.equal((await s.onHttps({ path: shell, headers: { ...FETCH, [TOKEN_HEADER]: token } })).status, 401, 'and never without the sign-in');
  // The local reader page keeps the old rule: a script's fetch of it never gets it, even with the token.
  assert.equal((await s.onHttps({ path: LITE, headers: { ...FETCH, Cookie: cookie, [TOKEN_HEADER]: token } })).status, 403);
});


// ---------------------------------------------------------------- the Tasks board on the phone's TLS address

const BOARD_PAGE = '/setup/transcript-reader/board/';
const BOARD_API = '/api/transcript-reader/';
const STATE_API = BOARD_API + 'state';
// The board's page is put together from files of this copy, so a scratch copy gets the real ones.
function boardCopy(root) {
  const here = __dirname;
  for (const [from, to] of [['board/page', 'board/page'], ['prototype/live.js', 'prototype/live.js'], ['prototype/vendor/markdown-it.min.js', 'prototype/vendor/markdown-it.min.js'],
    ['prototype/markdown.js', 'prototype/markdown.js'], ['prototype/undosend.js', 'prototype/undosend.js'], ['prototype/commentkey.js', 'prototype/commentkey.js'], ['prototype/docbatch.js', 'prototype/docbatch.js']]) {
    const source = path.join(here, from);
    const target = path.join(root, 'setup', 'transcript-reader', to);
    const isFolder = fs.statSync(source).isDirectory();
    fs.mkdirSync(isFolder ? target : path.dirname(target), { recursive: true });
    if (isFolder) for (const name of fs.readdirSync(source)) fs.copyFileSync(path.join(source, name), path.join(target, name));
    else fs.copyFileSync(source, target);
  }
}
async function bootBoard(t, board) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-cert-'));
  const cert = makeCertificate(dir, HOST);
  if (!cert) { t.skip('openssl cannot make a scratch certificate here'); return null; }
  const calls = [];
  const run = async (file, args) => { calls.push(args); return JSON.stringify({ schema: 'task-board.v1', session: { id: args[args.length - 1] }, threads: { session_list: [] } }); };
  // `warm: false`: server.js runs the reader with its watch on, and a reader that watches reads every session's board once, 1.5 s after it starts (board.js warmUp: `sessions`, through
  // this same run). A test that takes longer than 1.5 s (a busy machine: a process that was not scheduled for two seconds made "nothing was built for the phone" fail 10 of 10 runs, with
  // 1 !== 0) counted that start-up read as a build, and which of the two came first was the machine's. What the tests here count is what the phone's requests build; the warm start has
  // its own tests (board.test.js).
  const s = await boot({ secure: cert, board: { enabled: true, run, warm: false, ...board } });
  t.after(s.close);
  boardCopy(path.join(s.base, 'repo'));
  return { ...s, calls };
}

test('the board stays off the phone unless its own flag is on: not on the TLS address, not on the plain one, loopback as before', async (t) => {
  const s = await bootBoard(t, {});
  if (!s) return;
  const loopbackPage = await s.onLoopback({ path: BOARD_PAGE, headers: NAVIGATE });
  assert.equal(loopbackPage.status, 200);
  const token = tokenIn(loopbackPage.raw);  // the token is the server's, the same on every address: the flag is what keeps the board off the phone
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  const plain = await s.signedIn();
  for (const [urlPath, headers] of [[BOARD_PAGE, NAVIGATE], [BOARD_API + 'board-sessions', {}], [BOARD_API + 'board?session=big-boss', {}]]) {
    assert.equal((await s.onHttps({ path: urlPath, headers: { ...headers, Cookie: cookie, [TOKEN_HEADER]: token } })).status, 404, 'TLS ' + urlPath);
    assert.equal((await s.onTailnet({ path: urlPath, headers: { ...headers, Cookie: plain, [TOKEN_HEADER]: token } })).status, 404, 'plain ' + urlPath);
  }
  assert.equal(s.calls.length, 0, 'nothing was built for the phone');
  // The reader page's Tasks link follows the same line: its state says there is a board on loopback only, and nothing of one to the phone.
  const stateHeaders = (extra) => ({ ...extra, [TOKEN_HEADER]: token });
  assert.equal((await s.onLoopback({ path: STATE_API, headers: stateHeaders({}) })).json.board.page, BOARD_PAGE, 'loopback');
  assert.equal('board' in (await s.onHttps({ path: STATE_API, headers: stateHeaders({ Cookie: cookie }) })).json, false, 'TLS');
  assert.equal('board' in (await s.onTailnet({ path: STATE_API, headers: stateHeaders({ Cookie: plain }) })).json, false, 'plain');
});

test('with CONN_READER_BOARD_TAILNET the board opens on the TLS address behind the passcode, reads only, and never on the plain tailnet address', async (t) => {
  const s = await bootBoard(t, { tailnet: true, marks: true, answer: true, send: true });
  if (!s) return;
  // Signed out: the passcode page for the board's page, a refusal for its routes. Nothing of the board, no token.
  const out = await s.onHttps({ path: BOARD_PAGE, headers: NAVIGATE });
  assert.equal(out.status, 401);
  assert.match(out.raw, /Passcode/);
  assert.ok(!/reader-token|content="[0-9a-f]{64}"/.test(out.raw));
  for (const urlPath of [BOARD_API + 'board-sessions', BOARD_API + 'board?session=big-boss', BOARD_API + 'board-reply?session=big-boss&sid=x&uid=y']) assert.equal((await s.onHttps({ path: urlPath })).status, 401, urlPath);
  assert.equal(s.calls.length, 0);
  // Signed in: the page carries the token, the reads work with it and not without it, and every flagged write is refused on the phone even when its flag is on.
  const cookie = (await signInSecure(s)).headers['set-cookie'][0].split(';')[0];
  const page = await s.onHttps({ path: BOARD_PAGE, headers: { ...NAVIGATE, Cookie: cookie } });
  assert.equal(page.status, 200);
  assert.match(page.headers['content-security-policy'], /frame-ancestors 'none'/);
  const token = tokenIn(page.raw);
  assert.match(token, /^[0-9a-f]{64}$/);
  assert.equal((await s.onHttps({ path: BOARD_API + 'board-sessions', headers: { Cookie: cookie } })).status, 403, 'the session alone is not enough');
  const read = await s.onHttps({ path: BOARD_API + 'board?session=big-boss', headers: { Cookie: cookie, [TOKEN_HEADER]: token } });
  assert.equal(read.status, 200, read.raw);
  assert.deepEqual(read.json.write, { marks: false, answer: false, send: false, review: false }, 'the phone is told it cannot write');
  const own = await s.onLoopback({ path: BOARD_API + 'board?session=big-boss', headers: { [TOKEN_HEADER]: tokenIn((await s.onLoopback({ path: BOARD_PAGE, headers: NAVIGATE })).raw) } });
  assert.deepEqual(own.json.write, { marks: true, answer: true, send: true, review: false }, 'loopback keeps its flags');
  for (const name of ['board-mark', 'board-answer', 'board-worker', 'board-send']) {
    const refused = await s.onHttps({ method: 'POST', path: BOARD_API + name, headers: { Cookie: cookie, Origin: SECURE_ORIGIN(s), 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' }, body: { session: 'big-boss', session_id: A, text: 'from the phone' } });
    assert.equal(refused.status, 403, name);
    assert.equal(refused.json.code, 'not_on_the_phone', name);
  }
  assert.equal(s.herdr.prompts().length, 0, 'nothing was typed into a pane');
  // The reader page's Tasks link: the TLS address says the board is served (the phone's link shows), loopback too, the plain tailnet address says nothing of it.
  const stateOf = async (reach, headers) => (await reach({ path: STATE_API, headers })).json;
  assert.equal((await stateOf(s.onHttps, { Cookie: cookie, [TOKEN_HEADER]: token })).board.page, BOARD_PAGE, 'TLS');
  assert.equal((await stateOf(s.onLoopback, { [TOKEN_HEADER]: token })).board.page, BOARD_PAGE, 'loopback');
  assert.deepEqual((await stateOf(s.onHttps, { Cookie: cookie, [TOKEN_HEADER]: token })).board.write, { marks: false }, 'the phone is told a mark cannot be written from the conversation (it stays read only)');
  assert.deepEqual((await stateOf(s.onLoopback, { [TOKEN_HEADER]: token })).board.write, { marks: true }, 'loopback is told it can');
  // The plain tailnet address, signed in, still has no board.
  const plain = await s.signedIn();
  assert.equal('board' in (await stateOf(s.onTailnet, { Cookie: plain, [TOKEN_HEADER]: token })), false, 'plain tailnet: no Tasks link');
  assert.equal((await s.onTailnet({ path: BOARD_PAGE, headers: { ...NAVIGATE, Cookie: plain } })).status, 404);
  assert.equal((await s.onTailnet({ path: BOARD_API + 'board-sessions', headers: { Cookie: plain, [TOKEN_HEADER]: token } })).status, 404);
});

// ------------------------------------------------------------ refused requests: the log line and the page

const SECRETS = { token: 'f'.repeat(64), cookie: 'conn_session=SESSIONSECRET123', passcode: 'passcode-in-a-query-9', key: 'VIEWERKEYSECRET' };
const guardLines = (s) => s.lines.filter((line) => / Guard: /.test(line));

test('a guard tells onRefuse of each refusal once, with the Sec-Fetch-Site value that was refused, and a quiet probe is not one', () => {
  const told = [];
  const guard = createGuard({ port: 9000, onRefuse: (req, verdict) => told.push([req.method, verdict]) });
  const get = (headers) => ({ method: 'GET', headers: { host: 'localhost:9000', ...headers } });
  assert.equal(guard.check(get({ 'sec-fetch-site': 'same-origin' }), { requireToken: false }).ok, true);
  assert.equal(told.length, 0, 'an answer that passes is not a refusal');
  assert.deepEqual(guard.check(get({ 'sec-fetch-site': 'same-site' }), { requireToken: false }), { ok: false, status: 403, message: 'Cross-site request refused', fetchSite: 'same-site' });
  assert.equal(guard.check(get({ 'sec-fetch-site': 'cross-site' }), { requireToken: false }).fetchSite, 'cross-site');
  assert.equal(guard.check(get({ host: 'evil.example:9000' }), { requireToken: false }).fetchSite, undefined, 'only the Fetch-Metadata refusal names a site');
  assert.equal(guard.check(get({}), {}).message, 'Missing or invalid token');
  assert.deepEqual(told.map(([, verdict]) => verdict.message), ['Cross-site request refused', 'Cross-site request refused', 'Host not allowed for this endpoint', 'Missing or invalid token']);
  guard.check(get({ 'sec-fetch-site': 'cross-site' }), { requireToken: false, quiet: true });
  assert.equal(told.length, 4, 'a probe is not told');
  // A log that throws changes no answer.
  const broken = createGuard({ port: 9000, onRefuse: () => { throw new Error('disk full'); } });
  assert.equal(broken.check(get({ 'sec-fetch-site': 'cross-site' }), { requireToken: false }).ok, false);
  assert.equal(createGuard({ port: 9000 }).origin, 'http://localhost:9000');
  assert.equal(createGuard({ port: 8443, hosts: ['a.ts.net'], scheme: 'https' }).origin, 'https://a.ts.net:8443');
});

test('a refusal line names the request and holds no token, cookie, passcode, query or viewer key; control characters and long values are tamed', () => {
  const lines = [];
  const note = tailnet.refusalLog({ listener: 'tailnet-https', log: (line) => lines.push(line), now: () => Date.UTC(2026, 10, 12, 9, 30, 0) });
  const req = {
    method: 'GET', url: `/api/transcript-reader/html/${SECRETS.key}/page.html?token=${SECRETS.token}&passcode=${SECRETS.passcode}#frag`, socket: { remoteAddress: '100.64.0.9' },
    headers: { host: 'machine.tail1.ts.net:8443', origin: 'https://evil.example', 'sec-fetch-site': 'same-site', 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document',
      cookie: SECRETS.cookie, 'x-transcript-reader-token': SECRETS.token, authorization: 'Bearer ' + SECRETS.token, referer: 'https://evil.example/?' + SECRETS.passcode },
  };
  note(req, { status: 403, message: 'Cross-site request refused' });
  // The Referer is there by its origin only: the page it names, never its path or query (the passcode in it above).
  assert.deepEqual(lines, ['2026-11-12T09:30:00.000Z Guard: refused GET /api/transcript-reader/html/<key>/page.html on tailnet-https (403 Cross-site request refused) from=100.64.0.9'
    + ' host=machine.tail1.ts.net:8443 origin=https://evil.example sec-fetch-site=same-site sec-fetch-mode=navigate sec-fetch-dest=document referer-origin=https://evil.example sec-fetch-user=- cookie=yes ua=-']);
  for (const secret of Object.values(SECRETS)) assert.ok(!lines[0].includes(secret), secret);
  // Absent headers are "-"; a header with line breaks or a long run stays one short token on one line.
  note({ method: 'POST', url: '/x', headers: { host: 'h\r\nGuard: forged line', origin: 'o'.repeat(500) } }, { status: 403, message: 'Origin not allowed for this endpoint' });
  assert.equal(lines.length, 2);
  assert.ok(!/[\r\n]/.test(lines[1]));
  assert.match(lines[1], / from=- host=h\?\?Guard:\?forged\?line origin=o{120} sec-fetch-site=- sec-fetch-mode=- sec-fetch-dest=- sec-fetch-user=- cookie=no ua=-$/);
});

test('a refusal line names the page a link was on by the origin of its Referer, and only when there is one', () => {
  const lines = [];
  const note = tailnet.refusalLog({ listener: 'tailnet-https', log: (line) => lines.push(line), now: () => Date.UTC(2026, 10, 14, 9, 30, 0) });
  const refuse = (referer) => note({ method: 'GET', url: '/setup/transcript-reader/out/prototype.html', socket: { remoteAddress: '100.64.0.9' },
    headers: { host: 'machine.tail1.ts.net:8443', 'sec-fetch-site': 'cross-site', 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document', ...(referer === undefined ? {} : { referer }) } },
  { status: 403, message: 'Cross-site request refused' });
  refuse('http://100.88.77.50:4387/session/0123456789abcdef?x=1#frag');
  refuse('https://User:Secret@Other.example:8443/a/b?token=' + SECRETS.token);
  refuse('not an address');
  refuse('ftp://files.example/x');
  refuse('https://' + 'a'.repeat(300) + '.example/');
  refuse(undefined);
  refuse('');
  const tails = lines.map((line) => (/ referer-origin=(\S*) sec-fetch-user=/.exec(line) || [])[1]);
  assert.equal(tails[0], 'http://100.88.77.50:4387');
  assert.equal(tails[1], 'https://other.example:8443', 'no user name or password, no path, no query');
  assert.equal(tails[2], '-');
  assert.equal(tails[3], '-');
  assert.equal(tails[4].length, 120);
  assert.equal(tails[5], undefined, 'no Referer, no field: the line is the one it always was');
  assert.equal(tails[6], undefined);
  assert.match(lines[5], / sec-fetch-dest=document sec-fetch-user=- cookie=no ua=-$/);
  for (const line of lines) { assert.ok(!line.includes('Secret'), line); assert.ok(!line.includes(SECRETS.token), line); assert.ok(!line.includes('0123456789abcdef'), line); }
});

test('a page that fires at the address in a loop fills the log with 60 lines a minute at most, and the next minute says how many were left out', () => {
  const lines = [];
  let clock = Date.UTC(2026, 10, 12, 9, 0, 0);
  const note = tailnet.refusalLog({ listener: 'loopback', log: (line) => lines.push(line), now: () => clock });
  const refuse = () => note({ method: 'GET', url: '/', headers: {} }, { status: 403, message: 'Cross-site request refused' });
  for (let i = 0; i < 100; i += 1) refuse();
  assert.equal(lines.length, 60);
  clock += 30 * 1000;
  refuse();
  assert.equal(lines.length, 60, 'still inside the minute');
  clock += 31 * 1000;
  refuse();
  assert.equal(lines.length, 62);
  assert.match(lines[60], /Guard: 41 more refusals on loopback in the minute before were not logged$/);
  assert.match(lines[61], /Guard: refused GET \//);
});

const SAFARI = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1';

test('a refusal line says whether the browser did the load by itself, whether it sent a cookie (never which), and the app it is, as one token', () => {
  const lines = [];
  const note = tailnet.refusalLog({ listener: 'tailnet-https', log: (line) => lines.push(line), now: () => Date.UTC(2026, 10, 23, 9, 30, 0) });
  const refuse = (headers) => note({ method: 'GET', url: '/setup/transcript-reader/out/prototype.html', socket: { remoteAddress: '100.64.0.9' },
    headers: { host: 'machine.tail1.ts.net:8443', 'sec-fetch-site': 'cross-site', 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document', ...headers } }, { status: 403, message: 'Cross-site request refused' });
  refuse({ 'user-agent': SAFARI, cookie: SECRETS.cookie });
  refuse({ 'user-agent': SAFARI, 'sec-fetch-user': '?1' });
  refuse({ 'user-agent': 'x'.repeat(400) });
  refuse({ 'user-agent': 'Agent\r\nGuard: forged line' });
  refuse({});
  const facts = lines.map((line) => / sec-fetch-user=(\S+) cookie=(yes|no) ua=(\S+)$/.exec(line).slice(1));
  assert.deepEqual(facts[0], ['-', 'yes', 'Mozilla/5.0_(iPhone;_CPU_iPhone_OS_18_5_like_Mac_OS_X)_AppleWebKit/605.1.15_(KHTML,_like_Gecko)_Version/18.5_Mobile/15E148_Safari/604.1']);
  assert.deepEqual(facts[1].slice(0, 2), ['?1', 'no'], 'a tap or a typed address says so');
  assert.equal(facts[2][2].length, 160, 'a long User-Agent is cut');
  assert.equal(facts[3][2], 'Agent??Guard:_forged_line', 'a User-Agent with line breaks stays one token on one line');
  assert.deepEqual(facts[4], ['-', 'no', '-'], 'absent headers are "-"');
  for (const line of lines) { assert.ok(!/[\r\n]/.test(line)); assert.ok(!line.includes(SECRETS.cookie), 'no cookie value'); assert.ok(!line.includes('SESSIONSECRET'), 'no cookie value'); }
});

test('a page load is one line: the loads before a refusal show what the phone did, at most 30 a minute, and the next minute says how many were left out', () => {
  const lines = [];
  let clock = Date.UTC(2026, 10, 23, 9, 0, 0);
  const note = tailnet.pageLoadLog({ listener: 'tailnet-https', log: (line) => lines.push(line), now: () => clock });
  const load = (signedIn, headers = {}) => note({ method: 'GET', url: `/setup/transcript-reader/out/prototype.html?token=${SECRETS.token}#frag`, socket: { remoteAddress: '100.64.0.9' },
    headers: { host: 'machine.tail1.ts.net:8443', 'sec-fetch-site': 'same-origin', 'sec-fetch-user': '?1', 'user-agent': SAFARI, cookie: SECRETS.cookie, ...headers } }, signedIn);
  load(true);
  load(false, { 'sec-fetch-site': 'none', 'sec-fetch-user': undefined });
  assert.equal(lines[0], '2026-11-23T09:00:00.000Z Page load: GET /setup/transcript-reader/out/prototype.html on tailnet-https from=100.64.0.9 sec-fetch-site=same-origin signed-in=yes'
    + ' sec-fetch-user=?1 cookie=yes ua=' + SAFARI.replace(/ /g, '_'));
  assert.match(lines[1], / sec-fetch-site=none signed-in=no sec-fetch-user=- cookie=yes ua=/);
  for (const line of lines) for (const secret of Object.values(SECRETS)) assert.ok(!line.includes(secret), 'no ' + secret);
  for (let i = 0; i < 40; i += 1) load(true);
  assert.equal(lines.length, 30);
  clock += 61 * 1000;
  load(true);
  assert.equal(lines.length, 32);
  assert.match(lines[30], /Page load: 12 more on tailnet-https in the minute before were not logged$/);
  assert.match(lines[31], /Page load: GET /);
});

test('the listener writes a page-load line for a tab opening one of its pages, signed in or not, and for nothing else; a refused load is a Guard line only', async (t) => {
  const s = await boot();
  t.after(s.close);
  const cookie = await s.signedIn();
  const loadLines = () => s.lines.filter((line) => / Page load: /.test(line));
  const ua = { 'User-Agent': SAFARI };
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, ...ua } })).status, 401);
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, ...ua, Cookie: cookie } })).status, 200);
  assert.equal(loadLines().length, 2);
  assert.match(loadLines()[0], / signed-in=no sec-fetch-user=\S+ cookie=no ua=Mozilla\/5\.0_\(iPhone;/);
  assert.match(loadLines()[1], / signed-in=yes sec-fetch-user=\S+ cookie=yes ua=Mozilla\/5\.0_\(iPhone;/);
  // A fetch of the page's data, a sign-in page and a load the guard refuses are no page loads.
  await s.onTailnet({ path: '/transcript-reader/signin', headers: { ...NAVIGATE, ...ua } });
  await s.onTailnet({ path: LITE, headers: { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty', ...ua, Cookie: cookie } });
  assert.equal(loadLines().length, 2);
  const guardBefore = guardLines(s).length;
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, 'Sec-Fetch-Site': 'cross-site', ...ua, Cookie: cookie } })).status, 403);
  assert.equal(loadLines().length, 2, 'a refused load is not a page load');
  assert.equal(guardLines(s).length, guardBefore + 1);
  assert.match(guardLines(s).pop(), / sec-fetch-site=cross-site sec-fetch-mode=navigate sec-fetch-dest=document sec-fetch-user=\S+ cookie=yes ua=Mozilla\/5\.0_\(iPhone;/);
  for (const secret of [cookie, SECRETS.token]) assert.ok(!s.lines.join('\n').includes(secret), 'the log never holds a secret');
});

// ------------------------------------------------------------ the launch address (the Home Screen icon)

const LAUNCH = tailnet.LAUNCH;
const CROSS = { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' };
const hashOf = (text) => `'sha256-${require('crypto').createHash('sha256').update(text).digest('base64')}'`;
// The page's one script and the content policy that names it, out of a launch answer.
const launchParts = (response) => ({ script: (/<script>([\s\S]*?)<\/script>/.exec(response.raw) || [])[1], csp: response.headers['content-security-policy'] });

test('the launch address is a page load of another site that the phone listeners take, signed in or not, and it serves one static page with nothing of the reader in it', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = await s.signedIn();
  const listeners = [['plain', (options) => s.onTailnet(options), s.phone.origin], ['TLS', (options) => s.onHttps(options), SECURE_ORIGIN(s)]];
  for (const [name, ask, origin] of listeners) {
    const before = s.lines.length;
    const away = await ask({ path: LAUNCH, headers: { ...CROSS, 'User-Agent': SAFARI } });
    const signed = await ask({ path: LAUNCH, headers: { ...CROSS, Cookie: cookie } });
    const same = await ask({ path: LAUNCH + '?x=1', headers: { 'Sec-Fetch-Site': 'same-site', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' } });
    const typed = await ask({ path: LAUNCH, headers: NAVIGATE });
    for (const response of [away, signed, same, typed]) {
      assert.equal(response.status, 200, name);
      assert.match(response.headers['content-type'], /text\/html/);
      assert.equal(response.headers['cache-control'], 'no-store');
      assert.equal(response.headers['x-frame-options'], 'DENY');
      assert.equal(response.headers['cross-origin-opener-policy'], 'same-origin');
      assert.equal(response.headers['set-cookie'], undefined, 'it sets and renews nothing');
      const { script, csp } = launchParts(response);
      assert.ok(csp.includes(`script-src ${hashOf(script)}`), 'the policy names exactly this script');
      assert.match(csp, /^default-src 'none'; /);
      assert.ok(!/connect-src|frame-src/.test(csp) && /frame-ancestors 'none'/.test(csp));
      assert.ok(!/reader-token|page body|conn_session|passcode/i.test(response.raw.replace(/<style>[\s\S]*?<\/style>/, '').replace(/<script>[\s\S]*?<\/script>/, '')), 'nothing of the reader');
    }
    // The same bytes for everyone, and the page's address is the listener's own origin (never the request's Host or query).
    assert.equal(away.raw, signed.raw);
    assert.equal(away.raw, same.raw);
    assert.ok(away.raw.includes(`location.replace(${JSON.stringify(origin + LITE)})`), name + ': ' + away.raw.slice(-300));
    assert.ok(away.raw.includes(`<a class="button" href="${origin}${LITE}">Open the reader</a>`), 'the plain link, for a browser with no script');
    // One page-load line for each, the arrival from another site named as it came, and no refusal.
    const written = s.lines.slice(before);
    assert.equal(written.filter((line) => / Page load: /.test(line)).length, 4);
    assert.equal(written.filter((line) => / Guard: /.test(line)).length, 0, 'a load the launch address takes is no refusal');
    assert.match(written[0], new RegExp(`Page load: GET ${LAUNCH.replace(/\//g, '\\/')} on ${name === 'TLS' ? 'tailnet-https' : 'tailnet'} from=\\S+ sec-fetch-site=cross-site signed-in=no sec-fetch-user=- cookie=no ua=Mozilla`));
    assert.match(written[1], /sec-fetch-site=cross-site signed-in=yes /);
  }
});

test('the launch address takes nothing but a page load: a fetch, a frame, a picture, a POST, another Host or another Origin are refused as anywhere', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const bare = { 'Sec-Fetch-Site': 'cross-site' };
  for (const [what, options, status] of [
    ['a fetch of another site', { headers: { ...bare, 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' } }, 403],
    ['a no-cors fetch of another site', { headers: { ...bare, 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'empty' } }, 403],
    ['a frame of another site', { headers: { ...bare, 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'iframe' } }, 403],
    ['a picture of another site', { headers: { ...bare, 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'image' } }, 403],
    ['a page load with another Origin', { headers: { ...CROSS, Origin: 'https://evil.example' } }, 403],
    ['a page load of another Host', { headers: { ...CROSS, Host: 'evil.example:' + s.tailnetPort } }, 403],
    ['a POST', { method: 'POST', headers: { ...CROSS, 'Content-Type': 'application/json' }, body: {} }, 403],
  ]) {
    const response = await s.onTailnet({ path: LAUNCH, ...options });
    assert.equal(response.status, status, what);
    assert.ok(!/launch address/.test(response.raw) && !/location\.replace/.test(response.raw), what + ' gets no launch page');
  }
  // Only that exact address: a longer path or a query-less sibling is as refused as any page of another site.
  for (const target of [LAUNCH + '/', LAUNCH + 'x', LAUNCH + '/x', '/setup/transcript-reader/launch.html', '/setup/transcript-reader/Launch']) {
    assert.equal((await s.onTailnet({ path: target, headers: CROSS })).status, 403, target);
  }
});

test('every other route still refuses a page load of another site: the reader page, the root, the sign-in, the sealed copy, the API and the HTML viewer', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = await s.signedIn();
  for (const [name, ask] of [['plain', (o) => s.onTailnet(o)], ['TLS', (o) => s.onHttps(o)]]) {
    for (const target of [PAGE, '/', '/transcript-reader/signin', '/transcript-reader/signout', '/setup/transcript-reader/out/hosted/index.html', '/setup/transcript-reader/out/live/index.html',
      '/api/transcript-reader/state', '/api/transcript-reader/html-open']) {
      for (const headers of [CROSS, { ...CROSS, Cookie: cookie }, { ...CROSS, 'Sec-Fetch-Site': 'same-site' }]) {
        const response = await ask({ path: target, headers });
        assert.equal(response.status, 403, `${name} ${target}`);
        assert.ok(!response.raw.includes('page body') && !/reader-token/.test(response.raw), `${name} ${target} serves nothing of the reader`);
      }
    }
  }
});

test('the launch page hands over to the reader at once when it was started from the Home Screen, and stays to say how to add it in an ordinary tab', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const page = await s.onHttps({ path: LAUNCH, headers: CROSS });
  const { script } = launchParts(page);
  const address = SECURE_ORIGIN(s) + LITE;
  const run = ({ standalone, media }) => {
    const calls = { replaced: [], hidden: true, text: 'Opening the reader...' };
    const elements = { say: { set textContent(v) { calls.text = v; } }, how: { set hidden(v) { calls.hidden = v; } } };
    const window = { navigator: { standalone }, matchMedia: media === undefined ? undefined : () => ({ matches: media }) };
    require('vm').runInNewContext(script, { window, document: { getElementById: (id) => elements[id] }, location: { replace: (to) => calls.replaced.push(to) } });
    return calls;
  };
  assert.deepEqual(run({ standalone: true }).replaced, [address], 'an iOS Home Screen web app');
  assert.deepEqual(run({ standalone: false, media: true }).replaced, [address], 'any browser that says it runs as an installed app');
  for (const tab of [run({ standalone: false, media: false }), run({ standalone: undefined, media: undefined })]) {
    assert.deepEqual(tab.replaced, [], 'an ordinary tab stays, so the address saved for the icon is this one');
    assert.equal(tab.hidden, false);
    assert.equal(tab.text, 'This is the launch address.');
  }
  assert.match(page.raw, /tap Share, then Add to Home Screen/);
});

test('a refused page load of another site tells an old icon how to be added again, only where there is a launch address', () => {
  const verdict = { ok: false, status: 403, message: 'Cross-site request refused', fetchSite: 'cross-site' };
  const origin = 'https://machine.tail1.ts.net:8443';
  const page = tailnet.refusedPage(verdict, origin);
  assert.match(page, /Was it the Home Screen icon\? Open the launch address once, then add the reader to the Home Screen again from there:/);
  assert.ok(page.includes(`<a class="go launch" href="${origin}${LAUNCH}" aria-label="${origin}${LAUNCH}">`));
  assert.ok(page.includes(`<a class="go" href="${origin}${LITE}"`), 'the link to the reader stays first, and it is the lite page');
  assert.match(tailnet.refusedPage({ ...verdict, fetchSite: 'same-site' }, origin), /class="go launch"/, 'a load from the same site is told too');
  assert.doesNotMatch(tailnet.refusedPage({ ok: false, status: 403, message: 'Host not allowed for this endpoint' }, origin), /launch/i, 'a Host refusal is not an icon');
  assert.doesNotMatch(tailnet.refusedPage(verdict, origin, { ...tailnet.READER_SITE, launch: undefined }), /launch/i, 'a site with no launch address names none');
});

const refusedBody = (response) => response.raw.replace(/<style>[\s\S]*?<\/style>/, '');
// The reader's own address in the page: the link's target, and its text (with a break allowed after each slash so a phone wraps it at a path).
// Its accessible name is the whole address (aria-label), since a screen reader would read each break as a space.
const addressIn = (response) => {
  const link = response.raw.match(/<a class="go" href="([^"]*)" aria-label="([^"]*)">(.*?)<\/a>/);
  assert.ok(link, 'the page has the link');
  assert.equal(link[2], link[1]);
  return { href: link[1], text: link[3].replace(/<wbr>/g, '') };
};

test('a page load the guard refuses gets a short readable page, names same-site and cross-site as what they are, and writes one log line (plain tailnet listener)', async (t) => {
  const s = await boot();
  t.after(s.close);
  const home = `http://127.0.0.1:${s.tailnetPort}${LITE}`;
  const load = (site, extra = {}) => s.onTailnet({ path: LITE + `?token=${SECRETS.token}`, headers: { 'Sec-Fetch-Site': site, 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document', Cookie: SECRETS.cookie, [TOKEN_HEADER]: SECRETS.token, ...extra } });

  const same = await load('same-site');
  assert.equal(same.status, 403, 'the guard\'s status is kept');
  assert.match(same.headers['content-type'], /^text\/html/);
  assert.equal(same.headers['cache-control'], 'no-store');
  assert.match(refusedBody(same), /<h1>Opened from another page<\/h1>/);
  assert.match(refusedBody(same), /a link on a page of the same site, such as another port on this machine or another machine on your tailnet/);
  assert.doesNotMatch(refusedBody(same), /another site|Cross-site/i, 'a same-site load is not called cross-site');
  assert.deepEqual(addressIn(same), { href: home, text: home }, 'the reader\'s own address, as a link');
  assert.doesNotMatch(same.raw, /<script|onclick/i);

  const cross = await load('cross-site');
  assert.equal(cross.status, 403);
  assert.match(refusedBody(cross), /This address was opened from a link on a page of another site\./);
  assert.doesNotMatch(refusedBody(cross), /same site/i, 'a cross-site load is not called same-site');
  assert.equal(addressIn(cross).href, home);

  // Each of them is one line with the request's details, and none holds a secret.
  const written = guardLines(s);
  assert.equal(written.length, 2);
  assert.match(written[0], new RegExp(`^\\S+ Guard: refused GET ${LITE.replace(/\./g, '\\.')} on tailnet \\(403 Cross-site request refused\\) from=\\S+ host=127\\.0\\.0\\.1:${s.tailnetPort} origin=- sec-fetch-site=same-site sec-fetch-mode=navigate sec-fetch-dest=document sec-fetch-user=- cookie=yes ua=-$`));
  assert.match(written[1], /sec-fetch-site=cross-site sec-fetch-mode=navigate sec-fetch-dest=document sec-fetch-user=- cookie=yes ua=-$/);
  for (const secret of Object.values(SECRETS)) assert.ok(!s.lines.join('\n').includes(secret), 'the log never holds ' + secret);

  // The page's style is allowed by its hash alone, and it has no script to allow.
  const csp = same.headers['content-security-policy'];
  const hash = (text) => `'sha256-${require('crypto').createHash('sha256').update(text).digest('base64')}'`;
  assert.ok(csp.includes(`style-src ${hash(same.raw.match(/<style>([\s\S]*?)<\/style>/)[1])}`));
  assert.doesNotMatch(csp, /script-src/);
  assert.match(csp, /default-src 'none'/);
  assert.match(csp, /frame-ancestors 'none'/);
  assert.match(same.raw, /name="viewport"/);
  // The sentence for a refusal that is not about the site.
  const host = await load('none', { Host: 'evil.example:' + s.tailnetPort });
  assert.equal(host.status, 403);
  assert.match(refusedBody(host), /<h1>Not the reader's address<\/h1>/);
  assert.equal(addressIn(host).href, home, 'the link is the listener\'s own address, never the Host the request named');
  assert.ok(!host.raw.includes('evil.example'));
});

test('what is not a page load keeps its plain answer, and a same-origin or typed load is unchanged (plain tailnet listener)', async (t) => {
  const s = await boot();
  t.after(s.close);
  const kinds = {
    fetch: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' },
    'sub-resource': { 'Sec-Fetch-Site': 'same-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'script' },
    frame: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'iframe' },
    'no metadata but a site': { 'Sec-Fetch-Site': 'cross-site' },
  };
  for (const [name, headers] of Object.entries(kinds)) {
    for (const target of [PAGE, '/api/transcript-reader/state']) {
      const response = await s.onTailnet({ path: target, headers });
      assert.equal(response.status, 403, name);
      assert.match(response.headers['content-type'], /^text\/plain/, name);
      assert.equal(response.raw, 'Cross-site request refused', name);
    }
  }
  const post = await s.onTailnet({ method: 'POST', path: '/transcript-reader/signin', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' }, body: { passcode: PASSCODE } });
  assert.equal(post.status, 403);
  assert.equal(post.raw, 'Cross-site request refused', 'a POST is never answered with the page, whatever it says it is');
  assert.equal(guardLines(s).length, 4 * 2 + 1, 'each refusal is a line, the plain ones too');

  const before = guardLines(s).length;
  const typed = await s.onTailnet({ path: LITE, headers: NAVIGATE });
  assert.equal(typed.status, 401);
  assert.match(typed.raw, /type="password"/, 'a load from the address bar still gets the passcode page');
  const link = await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, 'Sec-Fetch-Site': 'same-origin' } });
  assert.equal(link.status, 401);
  assert.match(link.raw, /type="password"/, 'so does one from a link on the reader itself');
  assert.equal(guardLines(s).length, before, 'and neither is a refusal');
});

test('on the loopback listener a refused page load gets the page for the reader\'s own address, and a fetch keeps its JSON answer', async (t) => {
  const s = await boot();
  t.after(s.close);
  const home = `http://localhost:${s.port}${PAGE}`;
  const nav = (site, target = PAGE, extra = {}) => s.onLoopback({ path: target, headers: { 'Sec-Fetch-Site': site, 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document', ...extra } });
  for (const [site, words] of [['cross-site', /a link on a page of another site/], ['same-site', /a link on a page of the same site/]]) {
    // The page routes, a hosted object's and an API route's address: all pages when a tab opens them.
    for (const target of [PAGE, '/setup/transcript-reader/out/hosted/index.html', '/setup/transcript-reader/out/hosted/index.json', '/api/transcript-reader/state', '/setup/transcript-reader/out/hosted/sw.js']) {
      const response = await nav(site, target);
      assert.equal(response.status, 403, site + ' ' + target);
      assert.match(response.headers['content-type'], /^text\/html/, target);
      assert.match(refusedBody(response), words, target);
      assert.equal(addressIn(response).href, home, target);
      assert.doesNotMatch(refusedBody(response), /launch/i, target + ': the laptop\'s listener has no launch address to offer');
    }
  }
  assert.equal(guardLines(s).filter((line) => / on loopback \(403 Cross-site request refused\) /.test(line)).length, 10);
  const api = await s.onLoopback({ path: '/api/transcript-reader/state', headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' } });
  assert.equal(api.status, 403);
  assert.equal(api.json.code, 'refused');
  assert.equal(api.json.message, 'Cross-site request refused');
  const fetched = await s.onLoopback({ path: PAGE, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' } });
  assert.equal(fetched.raw, 'Cross-site request refused');
  assert.match(fetched.headers['content-type'], /^text\/plain/);
  // Same-origin and typed loads are what they were.
  assert.equal((await nav('none')).status, 200);
  assert.equal((await nav('same-origin')).status, 200);
  const before = guardLines(s).length;
  await nav('none');
  assert.equal(guardLines(s).length, before);
  // A viewer address is its own credential: a refused load of one never writes its key.
  const viewer = await s.onLoopback({ path: `/api/transcript-reader/html/${SECRETS.key}/page.html`, headers: { Host: 'evil.example:80' } });
  assert.equal(viewer.status, 403);
  assert.ok(!s.lines.join('\n').includes(SECRETS.key));
  assert.ok(guardLines(s).some((line) => line.includes('/api/transcript-reader/html/<key>/page.html on loopback')));
});

test('the TLS listener says refused page loads in its own words and address, and logs them as tailnet-https', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const home = `${SECURE_ORIGIN(s)}${LITE}`;
  const response = await s.onHttps({ path: LITE, headers: { 'Sec-Fetch-Site': 'same-site', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' } });
  assert.equal(response.status, 403);
  assert.match(response.headers['content-type'], /^text\/html/);
  assert.deepEqual(addressIn(response), { href: home, text: home }, 'the reader\'s name and port, as a link');
  assert.match(refusedBody(response), /same site/);
  const written = guardLines(s);
  assert.equal(written.length, 1);
  assert.match(written[0], new RegExp(`Guard: refused GET ${LITE.replace(/\./g, '\\.')} on tailnet-https \\(403 Cross-site request refused\\) from=\\S+ host=${HOST.replace(/\./g, '\\.')}:${s.httpsPort} origin=- sec-fetch-site=same-site `));
  const fetched = await s.onHttps({ path: LITE, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' } });
  assert.equal(fetched.raw, 'Cross-site request refused');
  assert.equal(guardLines(s).length, 2);
});

// ------------------------------------------------------------------ the phone gets the lite page (item 053: the phone ended the 65.7 MB page, and the reload was refused)

test('the phone\'s listeners name the lite page as the reader\'s address, and the laptop\'s keeps the full page', () => {
  assert.equal(tailnet.READER_SITE.home, LITE);
  assert.equal(tailnet.READER_SITE.replaces, PAGE);
  assert.equal(tailnet.FULL_PAGE, PAGE);
  assert.equal(tailnet.LITE_PAGE, LITE);
  assert.equal(tailnet.LAPTOP_SITE.home, PAGE);
  assert.equal(tailnet.LAPTOP_SITE.launch, null);
  assert.equal(tailnet.LAPTOP_SITE.replaces, null);
  assert.equal(tailnet.LAPTOP_SITE.signin, tailnet.READER_SITE.signin, 'the rest of the site is the same');
});

test('a signed-in load of the full page on a phone listener is sent to the lite page, keeping the query and leaving the #fragment to the browser; the laptop keeps the full page', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = await s.signedIn();
  for (const [name, ask] of [['plain', (options) => s.onTailnet(options)], ['TLS', (options) => s.onHttps(options)]]) {
    const before = s.lines.length;
    const plainLoad = await ask({ path: PAGE, headers: { ...NAVIGATE, Cookie: cookie } });
    assert.equal(plainLoad.status, 302, name);
    assert.equal(plainLoad.headers.location, LITE, name + ': the lite page, with nothing the request carried but its query');
    assert.equal(plainLoad.headers['cache-control'], 'no-store');
    assert.match(String(plainLoad.headers['set-cookie']), /^conn_session=[A-Za-z0-9_-]{43}; Path=\/; HttpOnly; SameSite=Strict/, 'the redirect renews the session like any signed-in request');
    assert.ok(!/page body/.test(plainLoad.raw), name + ': nothing of the full page is sent');
    // The query goes along (the lite page reads ?conn and ?watch); an address built from the request would be an open redirect, and is not.
    const withQuery = await ask({ path: PAGE + '?conn=2&watch=1', headers: { ...NAVIGATE, Cookie: cookie } });
    assert.equal(withQuery.headers.location, LITE + '?conn=2&watch=1');
    const hostile = await ask({ path: PAGE + '?next=//evil.example/&x=%0d%0aSet-Cookie:%20a=b', headers: { ...NAVIGATE, Cookie: cookie } });
    assert.equal(hostile.status, 302);
    assert.ok(hostile.headers.location.startsWith(LITE + '?'), 'the target is fixed: ' + hostile.headers.location);
    // Only a GET is sent on: a POST is not redirected (the page route answers it as it always did).
    assert.notEqual((await ask({ method: 'POST', path: PAGE, headers: { ...NAVIGATE, Cookie: cookie, 'Content-Type': 'application/json' }, body: {} })).status, 302);
    // Signed out, with a stale cookie, or from another site: no redirect, so nothing about the lite page or the session is given away.
    const signedOut = await ask({ path: PAGE, headers: NAVIGATE });
    assert.equal(signedOut.status, 401);
    assert.match(signedOut.raw, /Enter the passcode/);
    assert.equal((await ask({ path: PAGE, headers: { ...NAVIGATE, Cookie: 'conn_session=' + 'A'.repeat(43) } })).status, 401);
    const cross = await ask({ path: PAGE, headers: { ...CROSS, Cookie: cookie } });
    assert.equal(cross.status, 403);
    assert.equal(cross.headers.location, undefined);
    // The lite page itself is served, with the page's token, and a load of the full page is a page-load line then the lite page's.
    const lite = await ask({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
    assert.equal(lite.status, 200);
    assert.match(lite.raw, /lite page body/);
    assert.match(tokenIn(lite.raw), /^[0-9a-f]{64}$/);
    assert.ok(s.lines.slice(before).some((line) => / Page load: GET \/setup\/transcript-reader\/out\/prototype\.html /.test(line) && /signed-in=yes/.test(line)), 'the load of the full page is in the log');
  }
  // The laptop's listener is untouched: the full page, with its own token.
  const laptop = await s.onLoopback({ path: PAGE, headers: NAVIGATE });
  assert.equal(laptop.status, 200);
  assert.match(laptop.raw, /page body/);
  assert.ok(!/lite page body/.test(laptop.raw));
  assert.equal((await s.onLoopback({ path: LITE, headers: NAVIGATE })).status, 200, 'and the lite page, as before');
});

test('a cross-site page load with no Referer and no session cookie is what a browser does when it loads a page again by itself: it is refused, and the page says so and offers one button to the launch address', () => {
  const verdict = { ok: false, status: 403, message: 'Cross-site request refused', fetchSite: 'cross-site' };
  const origin = 'https://machine.tail1.ts.net:8443';
  const page = tailnet.refusedPage(verdict, origin, tailnet.READER_SITE, { referer: false, session: false });
  assert.match(page, /<h1>The reader needs your sign-in again<\/h1>/);
  assert.match(page, /This page was loaded again without your sign-in, most likely because the phone closed the page to free memory\. Tap the button to open the reader\./);
  assert.ok(page.includes(`<a class="button" href="${origin}${LAUNCH}">Open the reader</a>`), 'one button, to the launch address');
  assert.equal((page.match(/<a /g) || []).length, 1, 'and no other link');
  assert.doesNotMatch(page, /another site|Opened from another page|<script|onclick/i, 'it does not say the reader was opened from a link, and has no script');
  assert.match(page, /The reader's log on the laptop has this refusal\./);
  // Anything else keeps its words: a link on another page (it has a Referer), a request that carried a session cookie, a same-site load, a refusal that
  // is not about the site, a page that did not say what the request carried, and a site with no launch address.
  const old = /<h1>Opened from another page<\/h1>/;
  assert.match(tailnet.refusedPage(verdict, origin, tailnet.READER_SITE, { referer: true, session: false }), old);
  assert.match(tailnet.refusedPage(verdict, origin, tailnet.READER_SITE, { referer: false, session: true }), old);
  assert.match(tailnet.refusedPage({ ...verdict, fetchSite: 'same-site' }, origin, tailnet.READER_SITE, { referer: false, session: false }), old);
  assert.match(tailnet.refusedPage(verdict, origin), old);
  assert.match(tailnet.refusedPage(verdict, origin, tailnet.LAPTOP_SITE, { referer: false, session: false }), old);
  assert.doesNotMatch(tailnet.refusedPage({ ok: false, status: 403, message: 'Host not allowed for this endpoint' }, origin, tailnet.READER_SITE, { referer: false, session: false }), /sign-in again/);
});

test('on the phone\'s listeners the reload that is refused says so in the new words, and a link from another page keeps the old ones; the guard\'s answer is the same either way', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = await s.signedIn();
  for (const [name, ask, origin, listener] of [['plain', (options) => s.onTailnet(options), s.phone.origin, 'tailnet'], ['TLS', (options) => s.onHttps(options), SECURE_ORIGIN(s), 'tailnet-https']]) {
    const before = guardLines(s).length;
    // What the log shows the phone's browser sending: cross-site, navigate, document, no Referer, no cookie.
    const reload = await ask({ path: PAGE, headers: { ...CROSS, 'User-Agent': SAFARI } });
    assert.equal(reload.status, 403, name);
    assert.match(reload.headers['content-type'], /^text\/html/);
    assert.match(refusedBody(reload), /<h1>The reader needs your sign-in again<\/h1>/, name);
    assert.ok(reload.raw.includes(`<a class="button" href="${origin}${LAUNCH}">Open the reader</a>`), name);
    const lite = await ask({ path: LITE, headers: { ...CROSS, 'User-Agent': SAFARI } });
    assert.match(refusedBody(lite), /<h1>The reader needs your sign-in again<\/h1>/, name + ': the lite page is refused the same way');
    // A link from a page of another site names where it came from, and a request that carried the cookie is not a reload that lost it.
    const link = await ask({ path: PAGE, headers: { ...CROSS, Referer: 'https://other.example/' } });
    assert.equal(link.status, 403);
    assert.match(refusedBody(link), /<h1>Opened from another page<\/h1>/);
    const cookied = await ask({ path: PAGE, headers: { ...CROSS, Cookie: cookie } });
    assert.equal(cookied.status, 403);
    assert.match(refusedBody(cookied), /<h1>Opened from another page<\/h1>/);
    const written = guardLines(s).slice(before);
    assert.equal(written.length, 4, name + ': each is one refusal in the log');
    assert.ok(written.every((line) => line.includes(`on ${listener} (403 Cross-site request refused)`)));
    // The Referer is never put in a log line whole, and a refusal still serves nothing of the reader.
    assert.ok(!/page body|reader-token/.test(reload.raw + lite.raw + link.raw + cookied.raw));
  }
});

test('the lite page carries the number of turns to draw on a phone\'s listener and none on the laptop\'s, and the full page is never given one', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  const cookie = await s.signedIn();
  const tag = (response) => (response.raw.match(/<meta name="reader-turns" content="([^"]*)">/) || [])[1];
  assert.equal(PHONE_TURNS, 150);
  for (const [name, ask] of [['plain', (options) => s.onTailnet(options)], ['TLS', (options) => s.onHttps(options)]]) {
    const lite = await ask({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
    assert.equal(lite.status, 200, name);
    assert.equal(tag(lite), String(PHONE_TURNS), name + ': the phone\'s lite page draws the newest 150 turns');
    assert.match(tokenIn(lite.raw), /^[0-9a-f]{64}$/, 'and still carries its token');
  }
  const laptop = await s.onLoopback({ path: LITE, headers: NAVIGATE });
  assert.equal(laptop.status, 200);
  assert.equal(tag(laptop), '', 'the laptop\'s lite page (a Conn column, a tab on localhost) draws every turn');
  assert.equal(tag(await s.onLoopback({ path: PAGE, headers: NAVIGATE })), undefined, 'the fixture\'s full page has no tag to fill; the phone is sent away from it');
});

// ================================================================ phone hardening (security review of 2026-12-08, M2 and L7)
//
// A signed-in phone could send text to any listed agent, read almost any file under the home folder, and stay signed in for ever while it was used; and each listener had its own wrong-passcode
// throttle. These tests are the hardening: the phone's file scope, the wider secret list, a 7-day absolute session, a passcode again before Send, a read-only switch, and one throttle for every listener.

// A phone that is signed in, with the page's token, and a call for each kind of request.
async function phoneSession(s) {
  const cookie = await s.signedIn();
  const token = tokenIn((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } })).raw);
  const headers = { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' };
  const phone = (command, payload) => s.onTailnet({ method: 'POST', path: '/api/transcript-reader/' + command, headers, body: payload });
  const phoneGet = (command) => s.onTailnet({ path: '/api/transcript-reader/' + command, headers: { Cookie: cookie, [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' } });
  return { cookie, token, phone, phoneGet };
}
// The computer's own listener, with the page's token.
async function laptopSession(s) {
  const token = tokenIn((await s.onLoopback({ path: PAGE, headers: NAVIGATE })).raw);
  const loop = (command, payload) => s.onLoopback({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token }, body: payload });
  const loopGet = (command) => s.onLoopback({ path: '/api/transcript-reader/' + command, headers: { [TOKEN_HEADER]: token } });
  return { token, loop, loopGet };
}
const DAY = 24 * 3600 * 1000;

// ---- 1. what a narrowed phone may read (CONN_READER_PHONE_ROOTS): an allowlist of roots, no dot names, never the reader's own out/

test('a narrowed phone browses an allowlist of roots: with @default only ~/workspace and the Firstmate data folders, so the temp folder the computer may browse is out of the phone\'s reach', async (t) => {
  const s = await boot({ phoneRoots: '@default' });
  t.after(s.close);
  const docs = folderTree(s.base);
  const mk = (rel, text) => { const file = path.join(s.homeDir, ...rel.split('/')); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); return file; };
  const workspaceNote = mk('workspace/proj/notes.md', '# in the workspace\n');
  const taskReport = mk('fm-homes/main/data/task-1/report.md', '# a task report\n');
  const stateFile = mk('fm-homes/main/state/crew.status', 'working\n');
  const documentsFile = mk('Documents/private.md', '# private\n');
  const { phone } = await phoneSession(s);
  const { loop } = await laptopSession(s);
  const outside = (response, what) => { assert.equal(response.status, 403, what + ' ' + response.raw); assert.equal(response.json.code, 'outside', what); };

  assert.equal((await loop('dir-list', { path: docs })).status, 200, 'the computer browses the temp folder');
  outside(await phone('dir-list', { path: docs }), 'dir-list of the temp folder');
  outside(await phone('dir-open', { path: path.join(docs, 'a.md') }), 'dir-open of a file in it');
  outside(await phone('dir-find', { path: docs, q: 'deeper' }), 'dir-find in it');
  outside(await phone('folder-pins', { op: 'add', path: docs }), 'pinning it');
  // The places the setting leaves out, above and beside the roots.
  for (const place of [s.homeDir, path.join(s.homeDir, 'Documents'), path.join(s.homeDir, 'fm-homes'), path.join(s.homeDir, 'fm-homes', 'main'), path.join(s.homeDir, 'fm-homes', 'main', 'state')]) outside(await phone('dir-list', { path: place }), place);
  outside(await phone('dir-open', { path: documentsFile }), 'a file in Documents');
  outside(await phone('dir-open', { path: stateFile }), 'a Firstmate state file');
  // The roots themselves, and what is under them.
  const workspace = await phone('dir-list', { path: path.join(s.homeDir, 'workspace', 'proj') });
  assert.equal(workspace.status, 200, workspace.raw);
  assert.deepEqual(workspace.json.entries.map((e) => e.name), ['notes.md']);
  assert.equal(workspace.json.parent, fs.realpathSync(path.join(s.homeDir, 'workspace')), 'the way up goes to the root');
  const root = await phone('dir-list', { path: path.join(s.homeDir, 'workspace') });
  assert.equal(root.status, 200, root.raw);
  assert.equal(root.json.parent, null, 'and no further: the root is the top of what the phone sees');
  const data = await phone('dir-list', { path: path.join(s.homeDir, 'fm-homes', 'main', 'data') });
  assert.equal(data.status, 200, data.raw);
  assert.equal(data.json.parent, null);
  assert.equal((await phone('dir-open', { path: workspaceNote })).status, 200);
  const report = await phone('dir-open', { path: taskReport });
  assert.equal(report.status, 200, report.raw);
  assert.equal((await phone('md-open', { id: report.json.id })).json.text, '# a task report\n');
  // An id the computer chose for a file outside the phone's roots opens nothing on the phone, whatever the route.
  const chosen = await loop('dir-open', { path: path.join(docs, 'a.md') });
  outside(await phone('md-open', { id: chosen.json.id }), 'md-open of an id the computer chose');
  const page = await loop('dir-open', { path: path.join(docs, 'page.html') });
  outside(await phone('html-open', { id: page.json.id }), 'html-open');
  const picture = await loop('dir-open', { path: path.join(docs, 'shot.png') });
  outside(await phone('image-open', { id: picture.json.id }), 'image-open');
  const text = await loop('dir-open', { path: path.join(docs, 'notes.txt') });
  outside(await phone('text-open', { id: text.json.id }), 'text-open');
  assert.equal(chosen.status, 200);
});

test('with the roots at @default, the phone reads a report in any Firstmate home (a treehouse home or one in ~/fm-homes) and nowhere else, whatever FM_MAIN_HOME says', async (t) => {
  // The main home named by the variable lives outside the scratch home; it is not one of the homes Firstmate keeps there, so the phone has none of it.
  const main = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-main-home-'));
  fs.mkdirSync(path.join(main, 'data'));
  fs.writeFileSync(path.join(main, 'data', 'report.md'), '# the main home named by the variable\n');
  const s = await boot({ phoneRoots: '@default', env: { FM_MAIN_HOME: main } });
  t.after(s.close);
  const mk = (rel, text) => { const file = path.join(s.homeDir, ...rel.split('/')); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); return file; };
  const audit = mk('.treehouse/firstmate-0b1c2d/2/firstmate/data/security-review/report.md', '# the review\n');
  const mate = mk('.treehouse/firstmate-0ac572/1/firstmate/data/task-3/notes.md', '# a task in another pool\n');
  const older = mk('fm-homes/main/data/task-1/report.md', '# an older home\n');
  const state = mk('.treehouse/firstmate-0b1c2d/2/firstmate/state/crew.status', 'working\n');
  const config = mk('.treehouse/firstmate-0b1c2d/2/firstmate/config/notes.md', '# config\n');
  const hidden = mk('.treehouse/firstmate-0b1c2d/2/firstmate/data/.private/plan.md', '# inside a dot folder of a home\n');
  const otherTool = mk('.treehouse/some-other-tool/1/firstmate/data/report.md', '# not a Firstmate pool\n');
  const { phone } = await phoneSession(s);
  const { loop } = await laptopSession(s);
  for (const file of [audit, mate, older]) {
    const chosen = await phone('dir-open', { path: file });
    assert.equal(chosen.status, 200, file + ' ' + chosen.raw);
    assert.equal((await phone('md-open', { id: chosen.json.id })).status, 200, file);
  }
  // The dot folder the pool lives in (.treehouse) does not hide the home: the dot rule is about the path below the root.
  const root = await phone('dir-list', { path: path.join(s.homeDir, '.treehouse', 'firstmate-0b1c2d', '2', 'firstmate', 'data') });
  assert.equal(root.status, 200, root.raw);
  assert.deepEqual([root.json.parent, root.json.entries.map((e) => e.name)], [null, ['security-review']], 'and a dot folder inside the home is not listed');
  const outside = (response, what) => { assert.deepEqual([response.status, response.json.code], [403, 'outside'], what + ' ' + response.raw); };
  for (const [file, what] of [[state, 'the home\'s state folder'], [config, 'its config folder'], [hidden, 'a dot folder inside its data'], [otherTool, 'a pool that is not Firstmate\'s'], [path.join(main, 'data', 'report.md'), 'the main home that FM_MAIN_HOME names']]) {
    outside(await phone('dir-open', { path: file }), what);
  }
  for (const place of [path.join(s.homeDir, '.treehouse'), path.join(s.homeDir, '.treehouse', 'firstmate-0b1c2d', '2', 'firstmate')]) outside(await phone('dir-list', { path: place }), place);
  assert.equal((await loop('dir-open', { path: state })).status, 200, 'the computer reads them all');
});

test('the phone is told nothing of a place outside its roots, not even whether it exists: a path that is not there and a path that is, outside, are both 403 outside', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const { phone } = await phoneSession(s);
  const outside = path.join(os.tmpdir(), 'reader-phone-not-in-the-roots-' + process.pid);
  fs.mkdirSync(outside);
  t.after(() => fs.rmdirSync(outside));
  for (const place of [outside, path.join(outside, 'no-such-folder'), '/etc/hosts', '/etc/no-such-file', path.join(s.homeDir, '.ssh', 'id_ed25519'), path.join(s.homeDir, '.no-such-dot-folder')]) {
    for (const route of ['dir-list', 'dir-open', 'dir-find']) {
      const response = await phone(route, route === 'dir-find' ? { path: place, q: 'x' } : { path: place });
      assert.deepEqual([response.status, response.json.code], [403, 'outside'], route + ' ' + place);
    }
  }
  // Inside the roots a missing path is still a 404: the phone may know what is in the places it may browse.
  assert.equal((await phone('dir-list', { path: path.join(docs, 'no-such-folder') })).json.code, 'gone');
});

test('a link inside a root that leads outside it is not followed on the phone, and a root that is a link is judged by where it leads', async (t) => {
  const s = await boot({ phoneRoots: '@default' });
  t.after(s.close);
  const ws = path.join(s.homeDir, 'workspace');
  fs.mkdirSync(ws, { recursive: true });
  const elsewhere = path.join(s.base, 'elsewhere');
  fs.mkdirSync(elsewhere);
  fs.writeFileSync(path.join(elsewhere, 'outside-notes.md'), '# outside every root\n');
  fs.writeFileSync(path.join(ws, 'inside.md'), '# inside\n');
  fs.symlinkSync(elsewhere, path.join(ws, 'to-elsewhere'));
  fs.symlinkSync(path.join(elsewhere, 'outside-notes.md'), path.join(ws, 'link.md'));
  const { phone } = await phoneSession(s);
  const listing = await phone('dir-list', { path: ws });
  assert.equal(listing.status, 200, listing.raw);
  assert.deepEqual(listing.json.entries.map((e) => e.name), ['inside.md'], 'neither link is listed');
  assert.equal((await phone('dir-list', { path: path.join(ws, 'to-elsewhere') })).json.code, 'outside');
  assert.equal((await phone('dir-open', { path: path.join(ws, 'link.md') })).json.code, 'outside');
});

test('the phone never lists, finds or opens a dot file or a dot folder: not in a listing, not by name, not by path, not through an id the computer chose', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  fs.mkdirSync(path.join(docs, 'sub', '.private'), { recursive: true });
  fs.writeFileSync(path.join(docs, 'sub', '.private', 'plan.md'), '# a private plan\n');
  fs.writeFileSync(path.join(docs, 'sub', '.git-notes.md'), '# git notes\n');
  fs.writeFileSync(path.join(docs, 'sub', 'plain.md'), '# plain\n');
  const { phone } = await phoneSession(s);
  const { loop } = await laptopSession(s);
  const sub = await phone('dir-list', { path: path.join(docs, 'sub') });
  assert.deepEqual(sub.json.entries.map((e) => e.name).sort(), ['deeper.md', 'plain.md']);
  assert.deepEqual((await loop('dir-list', { path: path.join(docs, 'sub') })).json.entries.map((e) => e.name).sort(), ['.git-notes.md', '.private', 'deeper.md', 'plain.md'], 'the computer lists them');
  for (const target of [path.join(docs, 'sub', '.private'), path.join(docs, '.dot-dir')]) {
    const refused = await phone('dir-list', { path: target });
    assert.deepEqual([refused.status, refused.json.code], [403, 'outside'], target);
  }
  for (const file of [path.join(docs, 'sub', '.private', 'plan.md'), path.join(docs, 'sub', '.git-notes.md'), path.join(docs, '.dot-dir', 'inner.md')]) {
    const refused = await phone('dir-open', { path: file });
    assert.deepEqual([refused.status, refused.json.code], [403, 'outside'], file);
    const chosen = await loop('dir-open', { path: file });
    assert.equal(chosen.status, 200, 'the computer chooses it');
    for (const route of ['md-open', 'text-open']) {
      const read = await phone(route, { id: chosen.json.id });
      assert.deepEqual([read.status, read.json.code], [403, 'outside'], route + ' ' + file);
      assert.equal(/private plan|git notes|in a dot folder/.test(read.raw), false, route + ': nothing of it reached the phone');
    }
  }
  // The search does not enter a dot folder or name a dot file.
  assert.deepEqual((await phone('dir-find', { path: docs, q: 'plan' })).json.results, []);
  assert.deepEqual((await phone('dir-find', { path: docs, q: 'git-notes' })).json.results, []);
  assert.deepEqual((await phone('dir-find', { path: docs, q: 'plain' })).json.results.map((e) => e.name), ['plain.md']);
  assert.deepEqual((await loop('dir-find', { path: docs, q: 'plan' })).json.results.map((e) => e.name), ['plan.md'], 'the computer finds it');
});

test('the reader\'s own out/ folder and the passcode files are never the phone\'s, though they sit inside a root; and nobody opens them from the computer either', async (t) => {
  const s = await boot();
  t.after(s.close);
  const { phone } = await phoneSession(s);
  const { loop } = await laptopSession(s);
  const hash = JSON.parse(fs.readFileSync(s.passcodeFile, 'utf8')).hash;
  const sessionFile = path.join(s.passcodeFile + '.sessions', fs.readdirSync(s.passcodeFile + '.sessions')[0]);
  const transcriptReader = path.dirname(s.outDir);
  const config = path.dirname(s.passcodeFile);
  const outside = (response, what) => { assert.deepEqual([response.status, response.json.code], [403, 'outside'], what + ' ' + response.raw); assert.equal(response.raw.includes(hash), false); };
  // On the phone: not listed beside what is around them, not listed themselves, not opened.
  assert.equal((await phone('dir-list', { path: transcriptReader })).json.entries.some((e) => e.name === 'out'), false, 'out/ is not in its parent\'s listing');
  assert.equal((await loop('dir-list', { path: transcriptReader })).json.entries.some((e) => e.name === 'out'), true, 'it is at the computer');
  const configNames = (await phone('dir-list', { path: config })).json.entries.map((e) => e.name);
  assert.equal(configNames.some((name) => name.startsWith('passcode.json')), false, 'the passcode file and its sessions folder are not listed: ' + configNames);
  outside(await phone('dir-list', { path: s.outDir }), 'the out folder');
  outside(await phone('dir-list', { path: path.join(s.outDir, 'live') }), 'a folder in it');
  outside(await phone('dir-open', { path: path.join(s.outDir, 'sessions.txt') }), 'a file in it');
  outside(await phone('dir-open', { path: s.passcodeFile }), 'the passcode file');
  outside(await phone('dir-open', { path: sessionFile }), 'a session file');
  outside(await phone('dir-list', { path: s.passcodeFile + '.sessions' }), 'the sessions folder');
  outside(await phone('dir-find', { path: s.outDir, q: 'sessions' }), 'a search in out/');
  outside(await phone('folder-pins', { op: 'add', path: s.outDir }), 'pinning out/');
  assert.deepEqual((await phone('dir-find', { path: transcriptReader, q: 'sessions' })).json.results, [], 'a search from above does not find a file in out/');
  // At the computer: they are listed, as secret files, and never read.
  for (const file of [s.passcodeFile, sessionFile, path.join(s.outDir, 'sessions.txt'), path.join(s.outDir, 'live', 'index.html')]) {
    const chosen = await loop('dir-open', { path: file });
    assert.deepEqual([chosen.status, chosen.json.kind, chosen.json.why], [200, 'note', 'secret'], file);
    const read = await loop('text-open', { id: chosen.json.id });
    assert.deepEqual([read.json.kind, read.json.why, read.json.text], ['note', 'secret', undefined], file);
    assert.equal(chosen.raw.includes(hash) || read.raw.includes(hash), false, file + ': the hash is not returned');
  }
  const outListing = (await loop('dir-list', { path: s.outDir })).json.entries.filter((e) => e.kind !== 'dir');
  assert.ok(outListing.length > 0 && outListing.every((e) => e.kind === 'secret'), 'every file of out/ is a secret file at the computer: ' + JSON.stringify(outListing));
});

test('the HTML viewer on the phone loads only a file the phone may read: an address the computer was given for a file outside the roots, or in a dot folder, is a 404 there', async (t) => {
  const s = await boot({ phoneRoots: '@default' });
  t.after(s.close);
  const docs = folderTree(s.base);
  fs.writeFileSync(path.join(docs, '.dot-dir', 'sketch.html'), '<p>a dot-folder sketch</p>');
  const { loop } = await laptopSession(s);
  const frame = (urlPath) => s.onTailnet({ path: urlPath, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'iframe' } });
  await s.signedIn();
  for (const file of ['page.html', '.dot-dir/sketch.html']) {
    const chosen = await loop('dir-open', { path: path.join(docs, file) });
    const opened = await loop('html-open', { id: chosen.json.id });
    assert.equal(opened.status, 200, opened.raw);
    const viewer = opened.json.url;
    const atComputer = await s.onLoopback({ path: viewer, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'iframe' } });
    assert.equal(atComputer.status, 200, 'the computer shows it: ' + file);
    const onPhone = await frame(viewer);
    assert.equal(onPhone.status, 404, 'the phone does not: ' + file);
    assert.equal(/a page|dot-folder sketch/.test(onPhone.raw), false);
  }
});

test('the HTML viewer on the phone, with the folder in a root, still shows a file and what is beside it, but never a file that may hold secrets or one in a dot folder', async (t) => {
  const s = await boot();
  t.after(s.close);
  const sketch = path.join(fs.realpathSync(s.base), 'sketch');
  fs.mkdirSync(path.join(sketch, 'inner'), { recursive: true });
  fs.writeFileSync(path.join(sketch, 'region.html'), '<p>sketch</p>');
  fs.writeFileSync(path.join(sketch, 'inner', 'more.css'), 'body{margin:0}');
  fs.writeFileSync(path.join(sketch, 'tokens.css'), 'body{margin:1px}');
  fs.writeFileSync(path.join(sketch, HELD + 'data.json'), '{"line":"a-private-line"}');
  const { phone } = await phoneSession(s);
  const chosen = await phone('dir-open', { path: path.join(sketch, 'region.html') });
  const opened = await phone('html-open', { id: chosen.json.id });
  assert.equal(opened.status, 200, opened.raw);
  const frame = (urlPath) => s.onTailnet({ path: urlPath, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'script' } });
  assert.equal((await frame(opened.json.url)).status, 200);
  assert.equal((await frame(opened.json.url.replace('region.html', 'inner/more.css'))).status, 200);
  assert.equal((await frame(opened.json.url.replace('region.html', 'tokens.css'))).status, 200, 'a stylesheet with token in its name is the page\'s own, and is served (as at the computer)');
  assert.equal((await frame(opened.json.url.replace('region.html', HELD + 'data.json'))).status, 404, 'a file that may hold a secret is not');
});

// ---- 2. the wider secret list, on every listener

test('the secret list is one list for both listeners: a secret file is listed and never returned on the phone and at the computer, and a document, a stylesheet or source code with a word like token in its name opens as it always did', async (t) => {
  const s = await boot();
  t.after(s.close);
  const docs = folderTree(s.base);
  const held = [HELD + 'one.txt', HELD + 'two.json'];
  for (const name of held) fs.writeFileSync(path.join(docs, name), 'a-private-line-that-must-not-be-returned\n');
  // What the review of 2026-12-08 found the wider list had closed on this Mac: documents and source with the word in the name (their contents are plain prose and code).
  const opens = { 'design-tokens.md': ['md', '# design tokens\n'], 'secret-santa.md': ['md', '# a gift list\n'], 'SECRETS.md': ['md', '# notes\n'], 'tokens.css': ['code', 'body{margin:0}\n'], 'apiToken.js': ['code', 'export const x = 1;\n'] };
  for (const [name, [, text]] of Object.entries(opens)) fs.writeFileSync(path.join(docs, name), text);
  const { phone } = await phoneSession(s);
  const { loop } = await laptopSession(s);
  for (const [who, call] of [['the phone', phone], ['the computer', loop]]) {
    const listing = (await call('dir-list', { path: docs })).json;
    for (const name of held) assert.equal(listing.entries.find((e) => e.name === name).kind, 'secret', who + ' lists ' + name + ' as a secret file');
    for (const [name, [kind]] of Object.entries(opens)) assert.equal(listing.entries.find((e) => e.name === name).kind, kind, who + ' lists ' + name + ' as it always did');
    for (const name of held) {
      const chosen = await call('dir-open', { path: path.join(docs, name) });
      assert.deepEqual([chosen.status, chosen.json.kind, chosen.json.why], [200, 'note', 'secret'], who + ' ' + name);
      const read = await call('text-open', { id: chosen.json.id });
      assert.deepEqual([read.json.kind, read.json.why, read.json.text], ['note', 'secret', undefined], who + ' ' + name);
      assert.equal(chosen.raw.includes('must-not-be-returned') || read.raw.includes('must-not-be-returned'), false, who + ' ' + name + ': no secret reached it');
    }
    // A Markdown file the list refuses is refused by its own route too, and one it does not is read.
    fs.writeFileSync(path.join(docs, HELD + 'doc.md'), '# a-private-line-that-must-not-be-returned\n');
    const held_md = await call('dir-open', { path: path.join(docs, HELD + 'doc.md') });
    const refused = await call('md-open', { id: held_md.json.id });
    assert.deepEqual([refused.status, refused.json.code], [403, 'secret'], who);
    assert.equal(refused.raw.includes('must-not-be-returned'), false);
    const tokens = await call('dir-open', { path: path.join(docs, 'design-tokens.md') });
    assert.equal(tokens.json.kind, 'md', who + ': a document with token in its name is a document');
    assert.equal((await call('md-open', { id: tokens.json.id })).json.text, '# design tokens\n', who);
    const code = await call('dir-open', { path: path.join(docs, 'apiToken.js') });
    assert.equal((await call('text-open', { id: code.json.id })).json.text, 'export const x = 1;\n', who + ': source with token in its name is shown');
    assert.equal((await call('dir-open', { path: path.join(docs, 'a.md') })).json.kind, 'md', who + ': a plain name is what it was');
  }
});

// ---- 3. an absolute session lifetime

test('a session ends 7 days after the sign-in however much it is used, and its cookie says so; the 30-day idle limit stays inside it', async (t) => {
  const s = await boot();
  t.after(s.close);
  const signIn = await s.signIn(PASSCODE);
  assert.match(signIn.headers['set-cookie'][0], /; Max-Age=604800\b/, 'the cookie of a new sign-in lasts 7 days');
  const cookie = s.cookieFrom(signIn);
  const open = () => s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: cookie } });
  const maxAge = (response) => Number((response.headers['set-cookie'][0].match(/Max-Age=(\d+)/) || [])[1]);
  // Used every day, it renews its cookie only up to the 7th day.
  for (let day = 1; day <= 6; day += 1) {
    s.tick(DAY);
    const response = await open();
    assert.equal(response.status, 200, 'day ' + day);
    assert.ok(maxAge(response) <= (7 - day) * 86400 + 5 && maxAge(response) >= (7 - day) * 86400 - 5, `day ${day}: the cookie has ${(7 - day)} days left, not ${maxAge(response)} s`);
  }
  s.tick(DAY - 60 * 1000);
  assert.equal((await open()).status, 200, 'a minute before the 7 days are up');
  s.tick(2 * 60 * 1000);
  const over = await open();
  assert.equal(over.status, 401, 'used on every day, and still over after 7 days');
  assert.match(over.raw, /type="password"/, 'the passcode page');
  // The same on the API: a session that is over is no session for a route either.
  const api = await s.onTailnet({ path: '/api/transcript-reader/state', headers: { Cookie: cookie, 'Sec-Fetch-Site': 'same-origin' } });
  assert.deepEqual([api.status, api.json.code], [401, 'sign_in_required']);
  assert.equal((await s.signIn(PASSCODE)).status, 200, 'signing in again starts another 7 days');
  // Unused for 8 days is over too (the idle limit of 30 days is the longer of the two, so the 7 days are what matter).
  const second = s.cookieFrom(await s.signIn(PASSCODE));
  s.tick(8 * DAY);
  assert.equal((await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: second } })).status, 401);
});

test('a session file made before the absolute limit existed has no sign-in time and is no session', async (t) => {
  const s = await boot();
  t.after(s.close);
  const record = JSON.parse(fs.readFileSync(s.passcodeFile, 'utf8'));
  const crypto = require('crypto');
  const token = crypto.randomBytes(32).toString('base64url');
  const dir = s.passcodeFile + '.sessions';
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const file = path.join(dir, crypto.createHash('sha256').update(token).digest('hex'));
  // What an older reader wrote: an expiry 30 days out and the digest of the passcode generation, and nothing else.
  fs.writeFileSync(file, JSON.stringify({ exp: Date.now() + 30 * DAY, gen: crypto.createHash('sha256').update(String(record.hash)).digest('hex') }), { mode: 0o600 });
  const response = await s.onTailnet({ path: LITE, headers: { ...NAVIGATE, Cookie: 'conn_session=' + token } });
  assert.equal(response.status, 401, 'the phone signs in again once');
  assert.equal(fs.existsSync(file), false, 'and the old file is cleared away');
});

// ---- 4. a passcode again before Send, and a read-only phone

const STEP_UP_MS = 15 * 60 * 1000;
const sendBody = { session_id: A, text: 'from the phone' };

test('Send from the phone asks for the passcode again when the last passcode entry is older than 15 minutes; the passcode entered brings it back for 15 more, and nothing else asks', async (t) => {
  const s = await boot();
  t.after(s.close);
  const { cookie, token, phone, phoneGet } = await phoneSession(s);
  const stepUp = (passcode, headers = {}) => s.onTailnet({ method: 'POST', path: '/transcript-reader/stepup', headers: { Cookie: cookie, Origin: s.phone.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin', ...headers }, body: { passcode } });
  assert.equal((await phone('send', sendBody)).status, 200, 'just signed in: Send works');
  s.tick(STEP_UP_MS - 1000);
  assert.equal((await phone('send', sendBody)).status, 200, 'just under 15 minutes after the passcode');
  s.tick(2000);
  const asked = await phone('send', sendBody);
  assert.deepEqual([asked.status, asked.json.status, asked.json.code], [401, 'error', 'step_up_required']);
  assert.match(asked.json.message, /passcode/);
  assert.equal(s.herdr.prompts().length, 2, 'nothing was typed into a pane for the refused one');
  // Everything else still works on the same session: reading, and a change of a setting.
  assert.equal((await phoneGet('state')).status, 200);
  assert.equal((await phoneGet('pins')).status, 200);
  assert.equal((await phone('pins', { op: 'pin', session_id: A, turn: 'ex-1' })).status !== 401, true, 'a pin is not a Send');
  // A photo for a message is part of a Send: without the passcode again a stolen session could fill out/uploads/ to its cap.
  const uploads = path.join(s.outDir, 'uploads');
  const saved = () => (fs.existsSync(uploads) ? fs.readdirSync(uploads).length : 0);
  const savedBefore = saved();
  const photo = await phone('upload', { name: 'x.png', data: PNG.toString('base64') });
  assert.deepEqual([photo.status, photo.json.code], [401, 'step_up_required'], 'a photo is held back too');
  assert.equal(saved(), savedBefore, 'and nothing was saved');
  // The queue is a Send too (the hosted copy's), and the same passcode again is asked for.
  const queued = await phone('queue', { copy: 'hosted', id: '22222222-bbbb-4bbb-8bbb-bbbbbbbbbbb2', object: { session_id: A, text: 'queued from the phone', at: Date.now() / 1000 } });
  assert.deepEqual([queued.status, queued.json.code], [401, 'step_up_required']);
  // A wrong passcode does not bring it back, and counts as a wrong try.
  const wrong = await stepUp('not the passcode');
  assert.deepEqual([wrong.status, wrong.json.code], [401, 'wrong_passcode']);
  assert.equal((await phone('send', sendBody)).status, 401);
  const lines = s.lines.filter((line) => /step-up from/.test(line));
  assert.match(lines[lines.length - 1], /^\d{4}-\d\d-\d\dT[\d:.]+Z Tailnet: step-up from \S+: wrong passcode/, 'logged like a wrong sign-in');
  // The right one does, and Send works for 15 minutes.
  const right = await stepUp(PASSCODE);
  assert.equal(right.status, 200, right.raw);
  assert.equal(right.json.status, 'ok');
  assert.equal((await phone('send', sendBody)).status, 200, 'after the passcode');
  assert.equal((await phone('upload', { name: 'x.png', data: PNG.toString('base64') })).status, 200, 'and a photo is taken again');
  assert.equal(saved(), savedBefore + 1);
  assert.equal((await phoneGet('state')).status, 200, 'and the session is the same one');
  s.tick(STEP_UP_MS - 1000);
  assert.equal((await phone('send', sendBody)).status, 200);
  s.tick(2000);
  assert.equal((await phone('send', sendBody)).json.code, 'step_up_required', 'and 15 minutes later it asks again');
  // The passcode is never in the log.
  assert.equal(s.lines.some((line) => line.includes(PASSCODE) || line.includes('not the passcode')), false);
});

test('the step-up needs the same checks as every route: a session, the page\'s token, the phone\'s Host and Origin and a JSON body; it counts toward the wrong-passcode lock; and loopback never asks for it', async (t) => {
  const s = await boot();
  t.after(s.close);
  const { cookie, token } = await phoneSession(s);
  const post = (headers, body = { passcode: PASSCODE }) => s.onTailnet({ method: 'POST', path: '/transcript-reader/stepup', headers: { Origin: s.phone.origin, 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin', ...headers }, body });
  assert.equal((await post({ [TOKEN_HEADER]: token })).status, 401, 'no session');
  assert.equal((await post({ Cookie: cookie })).status, 403, 'a session and no token');
  assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: 'f'.repeat(64) })).status, 403, 'a wrong token');
  assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: token, Origin: 'http://evil.example' })).status, 403, 'another origin');
  assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'cross-site' })).status, 403, 'another site');
  assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: token, Host: s.loopback.host })).status, 403, 'another host');
  assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: token, 'Content-Type': 'text/plain' }, 'passcode=x')).status, 415, 'not JSON');
  assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: token }, { passcode: 12345678 })).status, 400, 'no passcode in it');
  assert.equal((await s.onTailnet({ path: '/transcript-reader/stepup', headers: { Cookie: cookie, ...NAVIGATE } })).status !== 200, true, 'a GET is not a step-up');
  // Three wrong passcodes lock the address, for the step-up and for the sign-in alike.
  for (let i = 0; i < 3; i += 1) assert.equal((await post({ Cookie: cookie, [TOKEN_HEADER]: token }, { passcode: 'wrong step ' + i })).status, 401);
  const locked = await post({ Cookie: cookie, [TOKEN_HEADER]: token });
  assert.deepEqual([locked.status, locked.json.code], [429, 'throttled']);
  assert.equal((await s.signIn(PASSCODE)).status, 429, 'the sign-in is locked by the step-up\'s wrong tries');
  // A request on the computer's own listener is never asked: no phone, no step-up, however old.
  const { loop } = await laptopSession(s);
  s.tick(3 * STEP_UP_MS);
  assert.equal((await loop('send', sendBody)).status, 200);
  assert.equal((await s.onLoopback({ method: 'POST', path: '/transcript-reader/stepup', headers: { Origin: s.loopback.origin, 'Content-Type': 'application/json' }, body: { passcode: PASSCODE } })).status, 404, 'and the route is not on loopback');
});

test('with CONN_READER_PHONE_READONLY=1 the phone cannot Send, upload, queue or change a setting; it still reads, and the computer is not held to it', async (t) => {
  const s = await boot({ readOnly: true });
  t.after(s.close);
  const docs = folderTree(s.base);
  const { phone, phoneGet } = await phoneSession(s);
  const { loop } = await laptopSession(s);
  const refused = (response, what) => { assert.deepEqual([response.status, response.json.status, response.json.code], [403, 'error', 'phone_read_only'], what + ' ' + response.raw); assert.match(response.json.message, /read only/i, what); };
  refused(await phone('send', sendBody), 'send');
  assert.equal(s.herdr.prompts().length, 0, 'nothing was typed into a pane');
  const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]), Buffer.from('IHDR'), Buffer.from([0, 0, 0, 2, 0, 0, 0, 2, 8, 2, 0, 0, 0]), Buffer.alloc(16)]);
  refused(await phone('upload', { name: 'x.png', data: png.toString('base64') }), 'upload');
  assert.equal(fs.existsSync(path.join(s.outDir, 'uploads')), false, 'no photo was saved');
  refused(await phone('queue', { copy: 'hosted', id: '33333333-cccc-4ccc-8ccc-ccccccccccc3', object: { session_id: A, text: 'x', at: 1 } }), 'queue');
  refused(await phone('unqueue', { copy: 'hosted', id: '33333333-cccc-4ccc-8ccc-ccccccccccc3' }), 'unqueue');
  for (const [command, payload] of [['pins', { op: 'pin' }], ['stars', { op: 'star' }], ['hidden', { op: 'hide' }], ['sheet-flags', { op: 'flag' }], ['reply-queue', { op: 'add' }], ['folder-pins', { op: 'add', path: docs }],
    ['add-tab', { session_id: A }], ['reopen', { session_id: A }], ['close', { session_id: A }], ['rerender', {}], ['copy-sync', { copy: 'hosted' }]]) refused(await phone(command, payload), command);
  assert.equal(fs.existsSync(path.join(s.outDir, 'folder-pins.json')), false, 'no pin was made');
  // What reads still reads: the state, the lists, a folder, a file, a search, an HTML file; and a Sync, which only rebuilds what is read.
  assert.equal((await phoneGet('state')).status, 200);
  for (const route of ['pins', 'stars', 'hidden', 'sheet-flags', 'reply-queue', 'folder-pins']) assert.equal((await phoneGet(route)).status, 200, route);
  assert.equal((await phone('dir-list', { path: docs })).status, 200);
  const chosen = await phone('dir-open', { path: path.join(docs, 'a.md') });
  assert.equal(chosen.status, 200);
  assert.equal((await phone('md-open', { id: chosen.json.id })).status, 200);
  assert.equal((await phone('text-open', { id: (await phone('dir-open', { path: path.join(docs, 'notes.txt') })).json.id })).status, 200);
  assert.equal((await phone('dir-find', { path: docs, q: 'deeper' })).status, 200);
  assert.equal((await phone('html-open', { id: (await phone('dir-open', { path: path.join(docs, 'page.html') })).json.id })).status, 200);
  assert.notEqual((await phone('sync', {})).json.code, 'phone_read_only', 'a Sync is a read');
  // The computer is not the phone: it sends, pins and uploads as before.
  assert.equal((await loop('send', sendBody)).status, 200);
  assert.equal((await loop('pins', { op: 'noop' })).json.code !== 'phone_read_only', true);
  assert.equal((await loop('folder-pins', { op: 'add', path: docs })).status, 200);
  // And a phone that is not read only can, as before (the other tests send from it): the switch is the only difference.
  const open = await boot();
  t.after(open.close);
  const openPhone = await phoneSession(open);
  assert.equal((await openPhone.phone('send', sendBody)).status, 200);
});

test('a read-only phone is refused before the step-up: the answer for Send is "read only", not a request for the passcode', async (t) => {
  const s = await boot({ readOnly: true });
  t.after(s.close);
  const { phone } = await phoneSession(s);
  s.tick(2 * STEP_UP_MS);
  assert.equal((await phone('send', sendBody)).json.code, 'phone_read_only');
});

// ---- 5. one wrong-passcode throttle for every listener, and a warning on a burst

test('one wrong-passcode throttle serves every listener of every server that shares the passcode file: wrong tries on one count against the others, and the lock holds on all of them', async (t) => {
  const s = await boot();
  t.after(s.close);
  const other = await boot({ sharedPasscodeFile: s.passcodeFile });   // the organizer's lane is the same module over the same files; a second reader server stands for it here
  t.after(other.close);
  const tickBoth = (ms) => { s.tick(ms); other.tick(ms); };   // each server keeps its own clock in these tests
  assert.equal((await s.signIn('wrong one 1')).status, 401);
  assert.equal((await other.signIn('wrong one 2')).status, 401);
  const third = await s.signIn('wrong one 3');
  assert.deepEqual([third.status, third.json.retry_after], [401, 30], 'the third wrong try in all locks the address');
  for (const [name, server] of [['the first server', s], ['the second', other]]) {
    const locked = await server.signIn(PASSCODE);
    assert.deepEqual([locked.status, locked.json.code], [429, 'throttled'], name + ' is locked too, for the right passcode');
  }
  tickBoth(31 * 1000);
  assert.equal((await other.signIn('wrong one 4')).json.retry_after, 60, 'the next lock is twice as long, counted across both');
  assert.equal((await s.signIn(PASSCODE)).status, 429);
  tickBoth(61 * 1000);
  assert.equal((await other.signIn(PASSCODE)).status, 200, 'and a right passcode on either ends the count for both');
  assert.equal((await s.signIn('wrong again 1')).status, 401);
  assert.equal((await other.signIn('wrong again 2')).status, 401);
  assert.equal((await s.signIn('wrong again 3')).json.retry_after, 30);
});

test('the plain and the TLS listener of one server share the throttle: three wrong tries between them lock the address on both', async (t) => {
  const s = await bootSecure(t);
  if (!s) return;
  assert.equal((await s.signIn('wrong one 1')).status, 401);
  assert.equal((await signInSecure(s, 'wrong one 2')).status, 401);
  assert.equal((await s.signIn('wrong one 3')).json.retry_after, 30);
  assert.equal((await s.signIn(PASSCODE)).status, 429);
  const secure = await signInSecure(s, PASSCODE);
  assert.deepEqual([secure.status, secure.json.code], [429, 'throttled'], 'the TLS listener is locked by the plain one\'s tries');
});

test('the shared throttle is one owner-only file beside the passcode file that holds addresses and times, never a passcode', async (t) => {
  const s = await boot();
  t.after(s.close);
  await s.signIn('wrong passcode to be counted');
  const file = s.passcodeFile + '.throttle';
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  const text = fs.readFileSync(file, 'utf8');
  assert.equal(text.includes('wrong passcode'), false);
  assert.match(text, /127\.0\.0\.1/);
  assert.equal(fs.readdirSync(path.dirname(file)).some((name) => name.endsWith('.tmp')), false, 'no leftover temporary file');
  // A damaged or removed file is no reason to stop throttling: the server's own count carries on.
  fs.writeFileSync(file, 'not json');
  assert.equal((await s.signIn('wrong passcode 2')).status, 401);
  fs.unlinkSync(file);
  assert.equal((await s.signIn('wrong passcode 3')).json.retry_after, 30, 'the count of this server survived the file');
});

test('five wrong passcodes within ten minutes are one warning line in the log, once, with no passcode in it', async (t) => {
  const s = await boot();
  t.after(s.close);
  const warnings = () => s.lines.filter((line) => /warning/i.test(line));
  const wrong = async (i) => { const r = await s.signIn('wrong burst passcode ' + i); assert.equal(r.status, 401); };
  await wrong(1); await wrong(2); await wrong(3);
  s.tick(31 * 1000); await wrong(4);
  assert.equal(warnings().length, 0, 'four wrong tries are not a burst');
  s.tick(61 * 1000); await wrong(5);
  assert.equal(warnings().length, 1, 'the fifth is');
  assert.match(warnings()[0], /^\d{4}-\d\d-\d\dT[\d:.]+Z Tailnet: warning: 5 wrong passcodes in the last 10 minutes from all addresses together \(the latest from (127\.0\.0\.1|::ffff:127\.0\.0\.1)\); someone may be guessing the passcode$/);
  s.tick(121 * 1000); await wrong(6);
  assert.equal(warnings().length, 1, 'a sixth in the same burst does not repeat it');
  assert.equal(s.lines.some((line) => line.includes('wrong burst passcode')), false, 'the log never holds a passcode');
  // Wrong tries spread out are not a burst.
  s.tick(11 * 60 * 1000);
  await wrong(7);
  s.tick(16 * 60 * 1000);
  await wrong(8);
  assert.equal(warnings().length, 1, 'wrong tries 11 and 16 minutes apart are not a burst');
  // Another burst, after the address has been quiet for an hour, is a warning again.
  s.tick(61 * 60 * 1000);
  await wrong(9); await wrong(10); await wrong(11);
  s.tick(31 * 1000); await wrong(12);
  s.tick(61 * 1000); await wrong(13);
  assert.equal(warnings().length, 2, 'a second burst is warned about too');
});

test('five wrong passcodes in ten minutes warn even when they are spread over the plain and the shared second server, and tries over ten minutes apart never do', async (t) => {
  const s = await boot();
  t.after(s.close);
  const other = await boot({ sharedPasscodeFile: s.passcodeFile });
  t.after(other.close);
  const warned = (server) => server.lines.filter((line) => /warning/i.test(line)).length;
  const tickBoth = (ms) => { s.tick(ms); other.tick(ms); };
  await s.signIn('w1'); await other.signIn('w2'); await s.signIn('w3');
  tickBoth(31 * 1000); await other.signIn('w4');
  tickBoth(61 * 1000); await other.signIn('w5');
  assert.equal(warned(s) + warned(other), 1, 'one warning for the burst, written by the server that saw the fifth');
  // Spread over more than ten minutes it is no burst.
  const slow = await boot();
  t.after(slow.close);
  for (let i = 0; i < 5; i += 1) { await slow.signIn('slow ' + i); slow.tick(11 * 60 * 1000); }
  assert.equal(warned(slow), 0);
});

// The throttle itself, over a file shared by two instances (two processes) and with the addresses that a loopback test cannot make: one list of wrong-try times for all of them.
test('five wrong passcodes in ten minutes are one burst however many addresses made them: the throttle keeps one list of wrong-try times for every address, in its file, and warns once', () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-throttle-')), 'throttle.json');
  let clock = 1_000_000;
  const first = tailnet.createThrottle(() => clock, file);
  const second = tailnet.createThrottle(() => clock, file);   // another process over the same file
  const wrongTry = (throttle, address) => { assert.equal(throttle.attempt(address), 0, address + ' may try'); return throttle.failed(); };
  const SECOND = 1000;
  // Four wrong tries from four addresses are no burst; the fifth, from a fifth address, is, and no address has had more than one.
  assert.equal(wrongTry(first, '100.64.0.1'), 0);
  clock += SECOND; assert.equal(wrongTry(second, '100.64.0.2'), 0);
  clock += SECOND; assert.equal(wrongTry(first, '100.64.0.3'), 0);
  clock += SECOND; assert.equal(wrongTry(second, '100.64.0.4'), 0);
  clock += SECOND; assert.equal(wrongTry(first, '100.64.0.5'), 5, 'the fifth wrong passcode in all is a burst');
  clock += SECOND; assert.equal(wrongTry(second, '100.64.0.6'), 0, 'a sixth in the same burst is not warned about again');
  // The list is in the file, as times and nothing else, so the other process had it.
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(Array.isArray(saved.wrong) && saved.wrong.length === 6 && saved.wrong.every(Number.isFinite), true, JSON.stringify(saved.wrong));
  assert.equal(JSON.stringify(saved.wrong).includes('100.64'), false, 'times, not addresses');
  // A right passcode from one address does not end the count of the others.
  clock += 11 * 60 * 1000;
  assert.equal(wrongTry(first, '100.64.1.1'), 0);
  assert.equal(wrongTry(second, '100.64.1.2'), 0);
  assert.equal(wrongTry(first, '100.64.1.3'), 0);
  first.passed('100.64.1.3');
  assert.equal(wrongTry(second, '100.64.1.4'), 0);
  assert.equal(wrongTry(first, '100.64.1.5'), 5, 'a second burst, a window after the first, is warned about again');
  // Tries spread over more than ten minutes, from many addresses, are no burst.
  const slow = tailnet.createThrottle(() => clock, path.join(path.dirname(file), 'slow.json'));
  for (let i = 0; i < 8; i += 1) { clock += 3 * 60 * 1000; assert.equal(wrongTry(slow, '100.64.2.' + i), 0, 'a wrong try ' + i + ' three minutes after the last'); }
});
