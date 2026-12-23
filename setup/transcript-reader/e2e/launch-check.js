#!/usr/bin/env node
'use strict';

// The launch address (the Home Screen icon), on a phone, in a real browser (Playwright). By hand, not part of `node --test` (it needs Playwright and
// its browsers, which the repo does not carry):
//
//   PLAYWRIGHT_PATH=<folder with node_modules/playwright> node setup/transcript-reader/e2e/launch-check.js <scratch folder> [screenshots folder]
//   ENGINE=chromium to run it in Chromium (Pixel 7 profile) instead of WebKit (iPhone profile, 390 px wide)
//
// A Home Screen web app is started by iOS from its saved address and the start is tagged cross-site, which the page route refuses. The check stands that
// start up as the user meets it: a page of another site (127.0.0.1 on another port; the reader's TLS address is https://localhost, which is another site) with
// links to the reader's addresses, opened in a window that says it is a standalone web app (navigator.standalone, as iOS does). It checks:
//   - before: the cross-site start of the page address is refused (the page that says why, one log line saying cross-site, navigate, document), and the
//     refusal page's one button (to the launch address) carries an old icon over to the reader (the lite page, where the phone's listeners send it);
//   - the launch address: a cross-site start gets through and hands over to the page in a same-origin step that carries the sign-in cookie (the log: the launch
//     page load cross-site and without the cookie, then the page load same-origin and signed in), with no refusal; in an ordinary tab it stays and says how to add it; signed out
//     it ends at the passcode page;
//   - still refused from another site: the page, the sign-in, the sealed copy, the lite page, the API (a page load each), and a fetch, a no-cors fetch and a
//     frame of the launch address itself.
// Nothing real is touched: no owner's session log, Herdr, port or passcode.

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { spawn, execFileSync } = require('child_process');

const PLAYWRIGHT = process.env.PLAYWRIGHT_PATH;
if (!PLAYWRIGHT) { process.stderr.write('Set PLAYWRIGHT_PATH to a folder with node_modules/playwright (and its browsers installed).\n'); process.exit(2); }
const { webkit, chromium, devices } = require(path.join(PLAYWRIGHT, 'node_modules', 'playwright'));
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-launch-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const CHROMIUM = process.env.ENGINE === 'chromium';
const PAGE = '/setup/transcript-reader/out/prototype.html';
const LITE = '/setup/transcript-reader/out/live/index.html';  // the phone's listeners send the phone here (phone-lite-check.js)
const LAUNCH = '/setup/transcript-reader/launch';
const PASSCODE = 'scratch passcode 1234';
const results = [];
const check = (ok, what, detail = '') => { results.push({ ok: Boolean(ok), what, detail }); process.stdout.write(`${ok ? 'PASS' : 'FAIL'}  ${what}${detail ? '  ' + detail : ''}\n`); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

// The reader server of the lab, as a child so its log (the Guard and Page load lines) is a file.
const SERVER = `
const path = require('path');
const [repo, home, bin, dir, port, plain, secure] = process.argv.slice(1);
const { start } = require(path.join(repo, 'setup', 'transcript-reader', 'server'));
start({ root: repo, port: Number(port),
  tailnet: { ip: '127.0.0.1', port: Number(plain), passcodeFile: path.join(dir, 'passcode.json'), https: { host: 'localhost', port: Number(secure), certFile: path.join(dir, 'cert', 'cert.pem'), keyFile: path.join(dir, 'cert', 'key.pem') } },
  env: { ...process.env, HOME: home, PATH: bin + path.delimiter + process.env.PATH } })
  .then((s) => process.stdout.write('READY\\n'), (e) => { process.stderr.write('FAILED ' + e.message + '\\n'); process.exit(1); });
`;

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const [port, plain, secure, otherPort] = [await freePort(), await freePort(), await freePort(), await freePort()];
  const SECURE = `https://localhost:${secure}`;
  const OTHER = `http://127.0.0.1:${otherPort}`;
  const world = JSON.parse(execFileSync('python3', [path.join(__dirname, 'pane_lab.py'), folder], { encoding: 'utf8', timeout: 240000 }).trim().split('\n').pop());
  fs.mkdirSync(path.join(folder, 'cert'), { recursive: true });
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', path.join(folder, 'cert', 'key.pem'), '-out', path.join(folder, 'cert', 'cert.pem'), '-days', '3', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost'], { stdio: 'ignore' });
  fs.chmodSync(path.join(folder, 'cert', 'key.pem'), 0o600);
  await require(path.join(folder, 'repo', 'setup', 'transcript-reader', 'tailnet')).writePasscodeFile(path.join(folder, 'passcode.json'), PASSCODE);
  const logFile = path.join(folder, 'server.log');
  fs.writeFileSync(logFile, '');
  const server = spawn(process.execPath, ['-e', SERVER, path.join(folder, 'repo'), world.home, world.bin, folder, String(port), String(plain), String(secure)], { stdio: ['ignore', 'pipe', fs.openSync(logFile, 'a')] });
  await new Promise((resolve, reject) => {
    let out = '';
    server.stdout.on('data', (c) => { out += String(c); if (/READY/.test(out)) resolve(); });
    server.on('exit', (code) => reject(new Error('lab server exited ' + code)));
    setTimeout(() => reject(new Error('lab server did not start')), 60000);
  });
  const lines = (pattern) => fs.readFileSync(logFile, 'utf8').split('\n').filter((l) => pattern.test(l));
  const mark = () => fs.readFileSync(logFile, 'utf8').split('\n').length - 1;  // the complete lines so far (the text ends with a newline)
  const since = (n, pattern) => fs.readFileSync(logFile, 'utf8').split('\n').slice(n).filter((l) => pattern.test(l)).map((l) => l.replace(/^\S+ /, '').replace(/ ua=\S+$/, ''));

  // The page of another site: links to the reader's addresses, a fetch and a frame of the launch address.
  const targets = { page: PAGE, launch: LAUNCH, signin: '/transcript-reader/signin', hosted: '/setup/transcript-reader/out/hosted/index.html', live: '/setup/transcript-reader/out/live/index.html', api: '/api/transcript-reader/state' };
  const other = http.createServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Referrer-Policy': 'no-referrer', 'Cache-Control': 'no-store' });
    res.end('<!doctype html><title>another site</title><meta name=viewport content="width=device-width">'
      + Object.entries(targets).map(([id, to]) => `<p><a id="${id}" href="${SECURE}${to}">${id}</a></p>`).join('')
      + `<p><button id="fetch" onclick="fetch('${SECURE}${LAUNCH}',{mode:'no-cors'}).catch(function(){}).then(function(){document.title='fetched'})">fetch</button></p>`
      + `<p><button id="frame" onclick="var f=document.createElement('iframe');f.id='f';f.src='${SECURE}${LAUNCH}';document.body.append(f)">frame</button></p>`);
  });
  await new Promise((resolve) => other.listen(otherPort, '127.0.0.1', resolve));

  const browser = await (CHROMIUM ? chromium : webkit).launch();
  const profile = CHROMIUM ? devices['Pixel 7'] : { ...devices['iPhone 15'], viewport: { width: 390, height: 844 } };
  // A window that says it is a Home Screen web app, as iOS does (navigator.standalone), and an ordinary tab.
  const context = async (standalone) => {
    const ctx = await browser.newContext({ ...profile, ignoreHTTPSErrors: true });
    if (standalone) await ctx.addInitScript(() => { Object.defineProperty(navigator, 'standalone', { get: () => true }); });
    return ctx;
  };
  process.stdout.write(`engine: ${CHROMIUM ? 'Chromium, Pixel 7 profile' : 'WebKit, iPhone profile (390 px)'}; reader ${SECURE}, another site ${OTHER}\n`);
  const signIn = async (page) => {
    await page.goto(SECURE + LITE);
    await page.waitForSelector('#p');
    await page.fill('#p', PASSCODE);
    await Promise.all([page.waitForURL(SECURE + LITE + '**', { timeout: 15000 }).catch(() => {}), page.click('#b')]);
    await page.waitForSelector('#bar', { timeout: 20000 });
  };
  const words = (page) => page.evaluate(() => document.body.innerText.replace(/\s+/g, ' ').slice(0, 220)).catch(() => '(no page)');
  const from = async (page, id) => { await page.goto(OTHER + '/'); await page.click('#' + id); await sleep(1800); };

  // ---------------------------------------------------------------- A. before: the cross-site start of the page address is refused
  {
    const ctx = await context(true);
    const page = await ctx.newPage();
    await signIn(page);
    const g = mark();
    await from(page, 'page');
    const refusal = since(g, /Guard: refused/);
    check(/needs your sign-in again/.test(await words(page)) && refusal.length === 1 && /\(403 Cross-site request refused\)/.test(refusal[0]) && /sec-fetch-site=cross-site sec-fetch-mode=navigate sec-fetch-dest=document/.test(refusal[0]),
      'A: a cross-site start of the page address, in a window that is a standalone web app and signed in, is refused: the page that says why and one log line (cross-site, navigate, document)', refusal.join(' | ') + ' || ' + await words(page));
    check((await page.locator('a.button').count()) === 1 && (await page.locator('a.button').getAttribute('href')) === SECURE + LAUNCH, 'A: the refusal page (the reload\'s words: no Referer, no cookie) has one button, to the launch address', await page.locator('a.button').getAttribute('href').catch(() => ''));
    await page.screenshot({ path: path.join(shots, '00-refused-with-launch-link.png') });
    const g2 = mark();
    await page.click('a.button');
    await page.waitForURL(SECURE + LITE + '**', { timeout: 15000 }).catch(() => {});
    await page.waitForSelector('#bar', { timeout: 20000 }).catch(() => {});
    check((await page.locator('#bar').count()) > 0 && page.url().startsWith(SECURE + LITE) && since(g2, /Guard: refused/).length === 0, 'A: the refusal page\'s button (a click on the reader\'s own page) carries the old icon over to the reader, signed in', page.url());
    await ctx.close();
  }

  // ---------------------------------------------------------------- B. the launch address, a cross-site start in a standalone web app
  {
    const ctx = await context(true);
    const page = await ctx.newPage();
    await signIn(page);
    const g = mark();
    await from(page, 'launch');
    await page.waitForSelector('#bar', { timeout: 20000 }).catch(() => {});
    const loads = since(g, /Page load:/);
    check((await page.locator('#bar').count()) > 0 && page.url().startsWith(SECURE + LITE), 'B: a cross-site start of the launch address, signed in, ends on the reader (the lite page)', page.url());
    check(since(g, /Guard: refused/).length === 0, 'B: no refusal', since(g, /Guard: refused/).join(' | '));
    // The launch page load is cross-site, so the browser keeps the SameSite=Strict cookie back from it (signed-in=no, cookie=no); the page load the launch
    // page starts is same-origin, and the cookie goes with it.
    check(loads.length === 2 && /GET \/setup\/transcript-reader\/launch on tailnet-https .* sec-fetch-site=cross-site signed-in=no sec-fetch-user=\S+ cookie=no/.test(loads[0]) && /GET \/setup\/transcript-reader\/out\/live\/index\.html on tailnet-https .* sec-fetch-site=same-origin signed-in=yes sec-fetch-user=\S+ cookie=yes/.test(loads[1]),
      'B: the log: the launch page load is cross-site (the Strict cookie is kept back from it), the hand-over page load is same-origin and signed in (the cookie goes with it)', loads.join(' | '));
    await ctx.close();
  }

  // ---------------------------------------------------------------- C. an ordinary tab stays and says how; signed out ends at the passcode page
  {
    const ctx = await context(false);
    const page = await ctx.newPage();
    await signIn(page);
    const g = mark();
    await from(page, 'launch');
    const text = await words(page);
    check(page.url() === SECURE + LAUNCH && /launch address/.test(text) && /Add to Home Screen/.test(text) && (await page.locator('#how').isVisible()), 'C: in an ordinary tab the launch page stays and says how to add it to the Home Screen', page.url() + ' || ' + text);
    check(since(g, /Guard: refused/).length === 0 && since(g, /Page load:/).length === 1, 'C: one page load, no refusal', since(g, /Page load:|Guard:/).join(' | '));
    for (const scheme of ['light', 'dark']) { await page.emulateMedia({ colorScheme: scheme }); await page.screenshot({ path: path.join(shots, `01-launch-tab-${scheme}.png`) }); }
    await page.click('a.button');
    await page.waitForURL(SECURE + LITE + '**', { timeout: 15000 }).catch(() => {});
    await page.waitForSelector('#bar', { timeout: 20000 }).catch(() => {});
    check((await page.locator('#bar').count()) > 0, 'C: the page\'s plain link opens the reader', page.url());
    await ctx.close();

    const fresh = await context(true);
    const lone = await fresh.newPage();
    const g2 = mark();
    await from(lone, 'launch');
    await lone.waitForSelector('#p', { timeout: 15000 }).catch(() => {});
    check((await lone.locator('#p').count()) > 0 && lone.url().startsWith(SECURE + LITE) && /signed-in=no/.test(since(g2, /Page load:/).pop() || ''), 'C: a window with no sign-in is handed over and ends at the passcode page, as any page load does', lone.url());
    await fresh.close();
  }

  // ---------------------------------------------------------------- D. everything else from another site is still refused
  {
    const ctx = await context(true);
    const page = await ctx.newPage();
    await signIn(page);
    for (const id of ['page', 'signin', 'hosted', 'live', 'api']) {
      const g = mark();
      await from(page, id);
      const refused = since(g, /Guard: refused/);
      check(/Opened from another page|needs your sign-in again/.test(await words(page)) && refused.length === 1 && refused[0].includes(targets[id].split('?')[0]) && /sec-fetch-site=cross-site sec-fetch-mode=navigate sec-fetch-dest=document/.test(refused[0]),
        `D: a page load of ${targets[id]} from another site is still refused, the page that says why, one log line`, refused.join(' | ') + ' || ' + await words(page));
      if (id === 'page') await page.screenshot({ path: path.join(shots, '02-page-still-refused.png') });
    }
    const g = mark();
    await page.goto(OTHER + '/'); await page.click('#fetch');
    for (let i = 0; i < 40 && !since(g, /Guard: refused/).length; i++) await sleep(250);  // the refusal is a line in the log: wait for it, not for a fixed time
    await sleep(300);
    const fetched = since(g, /Guard: refused/);
    check(fetched.length === 1 && /GET \/setup\/transcript-reader\/launch on tailnet-https .*sec-fetch-site=cross-site sec-fetch-mode=no-cors sec-fetch-dest=empty/.test(fetched[0]), 'D: a no-cors fetch of the launch address from another site is refused', fetched.join(' | '));
    const g2 = mark();
    await page.goto(OTHER + '/'); await page.click('#frame');
    for (let i = 0; i < 40 && !since(g2, /Guard: refused/).length; i++) await sleep(250);
    await sleep(300);
    const framed = since(g2, /Guard: refused/);
    const inside = await page.frames().find((f) => f.url().startsWith(SECURE)) ? await page.frames().find((f) => f.url().startsWith(SECURE)).evaluate(() => document.body.innerText).catch(() => '') : '';
    check(framed.length === 1 && /sec-fetch-dest=iframe/.test(framed[0]) && !/launch address|Opening the reader/.test(inside), 'D: a frame of the launch address from another site is refused and shows nothing of it', framed.join(' | ') + ' || ' + inside);
    await ctx.close();
  }

  other.close();
  await browser.close();
  server.kill();
  for (const pid of Object.values(world.pids || {})) { try { process.kill(pid); } catch (e) { /* gone */ } }
  const failed = results.filter((r) => !r.ok).length;
  process.stdout.write(`\n${results.length - failed} passed, ${failed} failed\n`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
