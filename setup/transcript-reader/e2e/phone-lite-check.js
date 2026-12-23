#!/usr/bin/env node
'use strict';

// The phone's reader is the lite page, end to end, on a phone, in a real browser (Playwright). By hand, not part of `node --test` (it needs Playwright and
// its browsers, which the repo does not carry):
//
//   PLAYWRIGHT_PATH=<folder with node_modules/playwright> node setup/transcript-reader/e2e/phone-lite-check.js <scratch folder> [screenshots folder]
//   BIG=<exchanges in each crew conversation>  (default 3000: about 3 MB each, the size of the owner's bigger conversations; the phone draws the newest 150 of them)
//   ENGINE=chromium to run it in Chromium (Pixel 7 profile) instead of WebKit (iPhone profile, 390 px wide)
//
// The phone's browser ended the 65.7 MB full page and loaded its address again with no sign-in, which the guard refused (ROADMAP, README "A phone that ends the
// page"). The phone's listeners now send the phone to the lite page, which holds only the conversation on screen. This runs the way the phone meets it,
// over the lab's TLS listener, in a window that says it is a Home Screen web app (navigator.standalone), with a made-up reader (pane_lab.py, a fake Herdr that
// records what it would type) and a page of another site (127.0.0.1 on another port, which is another site than the reader's https://localhost):
//   A. the Home Screen start: the launch address, started from another site, ends on the lite page signed in; the log shows the launch (cross-site, no cookie),
//      then the lite page (same-origin, signed in) and never the full page;
//   B. an old address: the full page's address (a bookmark, an old icon, typed) goes to the lite page, keeping #s=... and the query, and no byte of the full page is sent;
//   C. the picker, across the biggest conversations: every listed conversation is picked in turn, each draws only its newest turns (turnwindow.js), the page never loads again and the log gets no line;
//   G. the newest 150 turns of a long conversation are drawn and a row says how many are not; H. its button draws 150 earlier turns above, the turn on screen stays where it was;
//   I. a message link, "Your previous" and a search match that point before the first turn drawn draw it and land on it, in a window of its own when it is far back
//      (150 turns, never down to the newest), with a row below: "Show later turns", "Your next" beyond it, and "Go to the latest turn";
//   D. Send: a message typed on the phone is typed into the picked pane and no other;
//   E. the reload the phone does after it ended a page (cross-site, no Referer, no cookie): refused, the new words, one button to the launch address that leads
//      back to the lite page signed in; a link from a page that does send a Referer keeps the old words;
//   F. the laptop keeps the full page: its own listener serves it, and its lite page draws every turn.
// Nothing real is touched: no owner's session log, Herdr, port or passcode.

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { spawn, execFileSync } = require('child_process');

const PLAYWRIGHT = process.env.PLAYWRIGHT_PATH;
if (!PLAYWRIGHT) { process.stderr.write('Set PLAYWRIGHT_PATH to a folder with node_modules/playwright (and its browsers installed).\n'); process.exit(2); }
const { webkit, chromium, devices } = require(path.join(PLAYWRIGHT, 'node_modules', 'playwright'));
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-phone-lite-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const CHROMIUM = process.env.ENGINE === 'chromium';
const PAGE = '/setup/transcript-reader/out/prototype.html';
const LITE = '/setup/transcript-reader/out/live/index.html';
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
  // Chromium meets the reader over the lab's TLS listener, as the phone does. Playwright's WebKit does not: it loads a page from a self-signed address with
  // ignoreHTTPSErrors but refuses that page's fetches ("due to access control checks"), so the page's data never arrives. WebKit meets the plain tailnet listener
  // (http://127.0.0.1:<port>, the same lane without the TLS) and the other site is then localhost, which is another site than 127.0.0.1.
  const TLS = CHROMIUM;
  const SECURE = TLS ? `https://localhost:${secure}` : `http://127.0.0.1:${plain}`;  // the reader's address as the phone types it
  const OTHER = TLS ? `http://127.0.0.1:${otherPort}` : `http://localhost:${otherPort}`;
  const world = JSON.parse(execFileSync('python3', [path.join(__dirname, 'pane_lab.py'), folder], { encoding: 'utf8', timeout: 600000, env: { ...process.env, LAB_BIG_EXCHANGES: process.env.BIG || '3000', LAB_FILLERS: '12' } }).trim().split('\n').pop());
  const outDir = path.join(folder, 'repo', 'setup', 'transcript-reader', 'out');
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
  const mark = () => fs.readFileSync(logFile, 'utf8').split('\n').length - 1;  // the complete lines so far (the text ends with a newline)
  const since = (n, pattern) => fs.readFileSync(logFile, 'utf8').split('\n').slice(n).filter((l) => pattern.test(l)).map((l) => l.replace(/^\S+ /, '').replace(/ ua=\S+$/, ''));

  // The size of what the lab holds, as the evidence for "the biggest conversations": the full page, the lite page and the largest conversation objects.
  const mb = (file) => (fs.statSync(file).size / 1e6);
  const live = JSON.parse(fs.readFileSync(path.join(outDir, 'live', 'index.json'), 'utf8'));
  const sizes = live.conversations.map((c) => ({ id: c.id, turns: c.turns, mb: mb(path.join(outDir, 'live', c.object)) })).sort((a, b) => b.mb - a.mb);
  process.stdout.write(`lab: full page ${mb(path.join(outDir, 'prototype.html')).toFixed(1)} MB, lite page ${(mb(path.join(outDir, 'live', 'index.html'))).toFixed(2)} MB, ${sizes.length} conversations, the biggest ${sizes.slice(0, 5).map((c) => c.mb.toFixed(1) + ' MB/' + c.turns + ' turns').join(', ')}\n`);

  // Pages of other sites: one with no Referer (what a reload carries) and one that sends the page's origin as a Referer.
  const targets = { page: PAGE, live: LITE, launch: LAUNCH };
  const other = http.createServer((req, res) => {
    const withReferer = req.url.startsWith('/ref');
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Referrer-Policy': withReferer ? 'origin' : 'no-referrer', 'Cache-Control': 'no-store' });
    res.end('<!doctype html><title>another site</title><meta name=viewport content="width=device-width">'
      + Object.entries(targets).map(([id, to]) => `<p><a id="${id}" href="${SECURE}${to}">${id}</a></p>`).join(''));
  });
  await new Promise((resolve) => other.listen(otherPort, TLS ? '127.0.0.1' : 'localhost', resolve));

  const browser = await (CHROMIUM ? chromium : webkit).launch();
  const profile = CHROMIUM ? devices['Pixel 7'] : { ...devices['iPhone 15'], viewport: { width: 390, height: 844 } };
  const context = async (standalone) => {
    const ctx = await browser.newContext({ ...profile, ignoreHTTPSErrors: true });
    if (standalone) await ctx.addInitScript(() => { Object.defineProperty(navigator, 'standalone', { get: () => true }); });
    return ctx;
  };
  process.stdout.write(`engine: ${CHROMIUM ? 'Chromium, Pixel 7 profile' : 'WebKit, iPhone profile (390 px)'}; reader ${SECURE} (${TLS ? 'the TLS listener' : 'the plain tailnet listener'}), another site ${OTHER}\n`);
  const ready = (page) => page.waitForSelector('#bar', { timeout: 30000 });
  const signIn = async (page) => {
    await page.goto(SECURE + LITE);
    await page.waitForSelector('#p');
    await page.fill('#p', PASSCODE);
    await Promise.all([page.waitForURL(SECURE + LITE + '**', { timeout: 15000 }).catch(() => {}), page.click('#b')]);
    await ready(page);
  };
  const words = (page) => page.evaluate(() => document.body.innerText.replace(/\s+/g, ' ').slice(0, 260)).catch(() => '(no page)');
  const from = async (page, id, site = '/') => { await page.goto(OTHER + site); await page.click('#' + id); await sleep(1800); };
  const shown = (page) => page.evaluate(() => ({ title: document.title, nodes: document.querySelectorAll('#main *').length, text: (document.getElementById('main') || { innerText: '' }).innerText.length, earlier: (document.querySelector('.earlier-count') || { textContent: '' }).textContent })).catch(() => ({ title: '', nodes: 0, text: 0, earlier: '' }));
  const nameOf = (text) => { const parts = text.split(' · '); return /^(Idle|Working|Needs you|Done|Blocked|Waiting|Main)$/i.test(parts[0]) && parts.length > 1 ? parts[1] : parts[0]; };
  const sheet = (page, name, scheme) => (scheme ? page.emulateMedia({ colorScheme: scheme }) : Promise.resolve()).then(() => page.screenshot({ path: path.join(shots, name) }));

  // ---------------------------------------------------------------- A. the Home Screen start ends on the lite page
  let ctx = await context(true);
  let page = await ctx.newPage();
  const fullBytes = [];
  page.on('response', (r) => { if (r.url().includes('/out/prototype.html')) fullBytes.push(r.status()); });
  // What went wrong in the page, for a failed check: errors the page raised and requests that did not succeed (paths only).
  const trouble = [];
  page.on('pageerror', (e) => trouble.push('page error: ' + String(e && e.message).slice(0, 200)));
  page.on('console', (m) => { if (m.type() === 'error') trouble.push('console: ' + m.text().slice(0, 200)); });
  page.on('response', (r) => { if (r.status() >= 400) trouble.push(`${r.status()} ${new URL(r.url()).pathname}`); });
  await signIn(page);
  {
    const g = mark();
    await from(page, 'launch');
    await ready(page).catch(() => {});
    const loads = since(g, /Page load:/);
    check(page.url().startsWith(SECURE + LITE) && (await page.locator('#bar').count()) > 0, 'A: the launch address, started from another site in a Home Screen window, ends on the lite page', page.url());
    check(since(g, /Guard: refused/).length === 0, 'A: no refusal', since(g, /Guard: refused/).join(' | '));
    check(loads.length === 2 && /GET \/setup\/transcript-reader\/launch on (?:tailnet-https|tailnet) .* sec-fetch-site=cross-site signed-in=no sec-fetch-user=\S+ cookie=no/.test(loads[0])
      && /GET \/setup\/transcript-reader\/out\/live\/index\.html on (?:tailnet-https|tailnet) .* sec-fetch-site=same-origin signed-in=yes sec-fetch-user=\S+ cookie=yes/.test(loads[1]),
      'A: the log: the launch is cross-site without the cookie, the hand-over is the lite page, same-origin and signed in', loads.join(' | '));
    check(!loads.some((l) => /prototype\.html/.test(l)), 'A: the full page is never loaded', loads.join(' | '));
    await page.waitForFunction(() => { const sel = document.querySelector('select[name=session]'); return sel && sel.options.length > 10; }, null, { timeout: 30000 }).catch(() => {});
    const listed = await page.evaluate(() => { const sel = document.querySelector('select[name=session]'); return sel ? sel.options.length : 0; });
    check(listed === live.conversations.length, 'A: the lite page has the session picker with every listed conversation', `${listed} of ${live.conversations.length}`);
    await sheet(page, '01-lite-after-launch-light.png', 'light');
    await sheet(page, '01-lite-after-launch-dark.png', 'dark');
    await page.emulateMedia({ colorScheme: 'light' });
  }

  // ---------------------------------------------------------------- B. the full page's address goes to the lite page, keeping #s and the query
  {
    const one = live.conversations[1];
    const short = one.id;
    const g = mark();
    const before = fullBytes.length;
    await page.goto(SECURE + PAGE + `#s=${short}`);
    await ready(page).catch(() => {});
    const after = page.url();
    check(after === `${SECURE}${LITE}#s=${short}`, 'B: the full page\'s address, typed in a signed-in window, ends on the lite page with its #s=... kept', after);
    check(fullBytes.slice(before).every((s) => s === 302) && fullBytes.length > before, 'B: the answer to the full page\'s address is a redirect and nothing else (no byte of the 65 MB page)', fullBytes.slice(before).join(','));
    await page.waitForFunction(() => (document.getElementById('main') || { innerText: '' }).innerText.length > 500, null, { timeout: 60000 }).catch(() => {});
    const s = await shown(page);
    check(s.nodes > 100 && s.text > 500 && s.title.startsWith('crew-2'), 'B: the conversation named in the address is drawn', `${s.nodes} elements, "${s.title}"` + (s.nodes > 100 ? '' : ' || ' + await words(page) + ' || ' + trouble.slice(-4).join(' | ')));
    const loads = since(g, /Page load:/);
    check(loads.length === 2 && /prototype\.html .* signed-in=yes/.test(loads[0]) && /live\/index\.html .* signed-in=yes/.test(loads[1]), 'B: the log: the full page\'s address, then the lite page, both signed in', loads.join(' | '));
    await page.goto(SECURE + PAGE + `?conn=2&watch=1#s=${short}`);
    await ready(page).catch(() => {});
    check(page.url() === `${SECURE}${LITE}?conn=2&watch=1#s=${short}`, 'B: the query goes along (the lite page reads ?conn and ?watch)', page.url());
    await page.goto(SECURE + '/');
    await ready(page).catch(() => {});
    check(page.url().startsWith(SECURE + LITE), 'B: the front door (the address with nothing after it) is the lite page', page.url());
  }

  // ---------------------------------------------------------------- C. the picker across the conversations, the biggest included
  {
    await page.goto(SECURE + LITE);
    await ready(page);
    await page.evaluate(() => { window.__marker = Math.random(); window.__first = window.__marker; });
    await page.waitForSelector('select[name=session]', { timeout: 30000 }).catch(() => {});
    const all = await page.evaluate(() => { const sel = document.querySelector('select[name=session]'); return sel ? [...sel.options].filter((o) => o.value).map((o) => ({ value: o.value, text: o.text })) : []; });
    const options = all.slice(0, Number(process.env.PICKS || 12));  // the first 12 of the list: the eight crew conversations (each the size set by BIG) and four others
    const g = mark();
    const seen = [];
    for (const option of options) {
      const began = Date.now();
      await page.evaluate((value) => { const sel = document.querySelector('select[name=session]'); sel.value = value; sel.dispatchEvent(new Event('change', { bubbles: true })); }, option.value);
      // Drawn: the tab title is the picked conversation's name and the conversation has text on screen (the made-up Copilot and Codex conversations are a few lines).
      await page.waitForFunction((label) => document.title.startsWith(label) && (document.getElementById('main') || { innerText: '' }).innerText.length > 20, nameOf(option.text), { timeout: 120000 }).catch(() => {});
      const took = Date.now() - began;
      await sleep(250);
      const s = await shown(page);
      seen.push({ label: option.text, nodes: s.nodes, text: s.text, title: s.title, earlier: s.earlier, took, ok: s.title.startsWith(nameOf(option.text)) && s.text > 20 });
    }
    const drawn = seen.filter((s) => s.ok).length;
    const biggest = seen.slice().sort((a, b) => b.nodes - a.nodes).slice(0, 4);
    const times = seen.map((s) => s.took).sort((a, b) => a - b);
    check(drawn === options.length, `C: ${options.length} of the ${all.length} listed conversations were picked in turn (the first ${options.length}) and each drew its text`,
      seen.filter((s) => !s.ok).map((s) => `${s.label} (tab "${s.title}", ${s.nodes} elements, ${s.text} characters)`).join(', ') + ` (a pick took ${(times[0] / 1000).toFixed(1)} s at the least, ${(times[Math.floor(times.length / 2)] / 1000).toFixed(1)} s in the middle and ${(times[times.length - 1] / 1000).toFixed(1)} s at the most to draw)`);
    check(biggest[0].nodes < 10000, 'C: no conversation draws more than 10,000 elements (the newest 150 turns, about 20 elements each, of conversations that would be 63,000)', biggest.map((b) => `${b.label.replace(/^.* · /, '')}: ${b.nodes} elements`).join(' | '));
    check(seen.filter((x) => /crew-\d$/.test(x.label)).every((x) => /2,?850 turns before this are not shown/.test(x.earlier)), 'C: each long conversation has the row that says 2,850 turns are not shown', seen.map((x) => x.earlier).join(' | '));
    check(await page.evaluate(() => window.__marker === window.__first), 'C: the page never loaded again while the picker moved across them (same page, same script state)');
    check(since(g, /Page load:|Guard:/).length === 0, 'C: no page load and no refusal in the log', since(g, /Page load:|Guard:/).join(' | '));
    check(page.url().startsWith(SECURE + LITE + '#s='), 'C: the address follows the pick (#s=...)', page.url());
    await sheet(page, '02-picked-biggest.png');
  }

  // ---------------------------------------------------------------- G, H, I. only the newest turns are drawn; Show earlier; a link, a jump and a search that point before them
  {
    const crew2 = live.conversations.find((c) => c.pane && c.pane.label === 'crew-2');
    const exchanges = JSON.parse(fs.readFileSync(path.join(outDir, 'live', crew2.object), 'utf8')).exchanges;
    const at = (text) => exchanges.findIndex((e) => e.input === text);
    const pickCrew2 = () => page.evaluate(() => { const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find((x) => /crew-2$/.test(x.text)); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); });
    const turnsNow = () => page.evaluate(() => ({ nodes: document.querySelectorAll('#main *').length, turns: document.querySelectorAll('#main > [id^="ex-"]').length, first: (document.querySelector('#main > [id^="ex-"]') || { id: 'ex--1' }).id, row: (document.querySelector('.earlier-count') || { textContent: '' }).textContent, button: (document.querySelector('.earlier button') || { textContent: '' }).textContent }));
    const topOf = (id) => page.evaluate((id) => { const el = document.getElementById(id); return el ? Math.round(el.getBoundingClientRect().top) : null; }, id);
    await pickCrew2();
    await page.waitForFunction(() => document.title.startsWith('crew-2') && document.querySelector('.earlier'), null, { timeout: 60000 }).catch(() => {});
    await sleep(500);
    const first = await turnsNow();
    check(first.nodes < 10000 && first.turns >= 100 && first.turns <= 160 && /2,?850 turns before this are not shown/.test(first.row) && /^Show 150 earlier turns$/.test(first.button) && first.first === 'ex-2850',
      'G: crew-2 (3,000 turns) draws its newest 150 (the first is turn 2850), with a row that says 2,850 are not shown and a button for 150 more', JSON.stringify(first));
    await page.evaluate(() => window.scrollTo(0, 0));
    await sleep(300);
    await sheet(page, '02a-earlier-row-light.png', 'light');
    await sheet(page, '02a-earlier-row-dark.png', 'dark');
    await page.emulateMedia({ colorScheme: 'light' });
    const topBefore = await topOf('ex-2850');
    await page.evaluate(() => document.querySelector('.earlier button').click());
    await page.waitForFunction(() => /2,?700 turns before/.test((document.querySelector('.earlier-count') || { textContent: '' }).textContent), null, { timeout: 30000 }).catch(() => {});
    await sleep(300);
    const more = await turnsNow();
    const topAfter = await topOf('ex-2850');
    check(/2,?700 turns before this are not shown/.test(more.row) && more.first === 'ex-2700' && more.turns >= first.turns + 140, 'H: "Show 150 earlier turns" draws 150 more above the first (turn 2700 is now the first, the row says 2,700)', JSON.stringify(more));
    check(topBefore !== null && topAfter !== null && Math.abs(topAfter - topBefore) <= 2, 'H: the turn that was first on screen stays where it was while the earlier ones are drawn above it', `${topBefore}px, then ${topAfter}px`);
    await page.screenshot({ path: path.join(shots, '02b-show-earlier.png') });

    // a message link to turn 40, on the page that is open (the address changes in place: the page is not loaded again)
    const uid = exchanges[at('Earlier question 40 in crew-2')].uid;
    await page.evaluate(([id, m]) => { location.hash = `#s=${id}&m=${m}`; }, [crew2.id, uid]);
    await page.waitForFunction(() => document.getElementById('ex-40'), null, { timeout: 30000 }).catch(() => {});
    await sleep(900);
    const linked = await page.evaluate(() => { const el = document.getElementById('ex-40'); const r = el ? el.getBoundingClientRect() : null; const bar = document.getElementById('bar').offsetHeight; return { there: Boolean(el), visible: Boolean(r && r.bottom > bar && r.top < innerHeight), target: Boolean(document.querySelector('.is-target')), row: (document.querySelector('.earlier-count') || { textContent: '' }).textContent, nodes: document.querySelectorAll('#main *').length, same: window.__marker === window.__first }; });
    check(linked.there && linked.visible && /^32 turns before this are not shown$/.test(linked.row) && linked.same && linked.nodes < 10000,
      'I: a message link to turn 40, far before the first turn drawn, draws a window of 150 turns around it (from turn 32, not down to the newest: under 10,000 elements) and lands on it; the page was not loaded again', JSON.stringify(linked));
    const laterText = () => page.evaluate(() => (document.querySelector('.earlier.later .earlier-count') || { textContent: '' }).textContent);
    check(/^2,?818 later turns are not shown$/.test(await laterText()), 'I: the row below the window says 2,818 later turns are not shown', await laterText());
    await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
    await sleep(400);
    await sheet(page, '02e-later-row-light.png', 'light');
    await sheet(page, '02e-later-row-dark.png', 'dark');
    await page.emulateMedia({ colorScheme: 'light' });

    // "Your previous": at the top of what is drawn, the one before it is drawn and shown
    await page.evaluate(() => window.scrollTo(0, 0));
    await sleep(300);
    const beforeJump = await turnsNow();
    await page.evaluate(() => document.getElementById('jump-prev').click());
    await sleep(900);
    const jumped = await turnsNow();
    const reached = await page.evaluate((id) => { const el = document.getElementById(id); const r = el ? el.getBoundingClientRect() : null; return Boolean(r && r.bottom > document.getElementById('bar').offsetHeight && r.top < innerHeight); }, 'ex-31');
    check(Number(beforeJump.first.slice(3)) === 32 && Number(jumped.first.slice(3)) < 32 && reached, 'I: "Your previous" at the top of the drawn turns draws the message before it (turn 31) and goes to it', `${beforeJump.first} then ${jumped.first}; turn 31 in view: ${reached}`);

    // a search match before the first turn drawn (the search starts at the match nearest the place being read, so it is opened at the top of what is drawn)
    await page.evaluate(() => window.scrollTo(0, 0));
    await sleep(500);
    const start = Number((await turnsNow()).first.slice(3));
    await page.evaluate(() => document.getElementById('search-toggle').click());
    await page.fill('#search-input', 'Earlier question');
    await page.waitForFunction(() => /\d/.test((document.getElementById('search-count') || { textContent: '' }).textContent), null, { timeout: 30000 }).catch(() => {});
    await sleep(800);
    // "Previous match" steps back from the match nearest the place being read (the message link's turn 40 here), one match a press: it passes the first turn drawn after a few presses.
    for (let press = 0; press < 30; press++) {
      await page.evaluate(() => document.getElementById('search-prev').click());
      await sleep(400);
      if (Number((await turnsNow()).first.slice(3)) < start) break;
    }
    await sleep(900);
    const hit = await page.evaluate(() => { const t = document.querySelector('#main > [id^="ex-"]'); const mark = document.querySelector('.is-target'); const r = mark ? mark.getBoundingClientRect() : null; return { first: t ? Number(t.id.slice(3)) : -1, visible: Boolean(r && r.bottom > document.getElementById('bar').offsetHeight && r.top < innerHeight) }; });
    check(hit.first >= 0 && hit.first < start && hit.visible, 'I: a search match before the first turn drawn draws it and shows it', `the first turn drawn was ${start}, now ${hit.first}; the match is in view: ${hit.visible}`);
    await page.evaluate(() => document.getElementById('search-close').click());
    await sheet(page, '02c-after-search-match.png');

    // the window is detached from the newest turns: later turns, the next message of yours beyond it, and the way back
    const detached = await turnsNow();
    const laterBefore = Number(String(await laterText()).replace(/\D/g, ''));
    await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
    await sleep(300);
    await page.evaluate(() => document.querySelector('.earlier.later button').click());
    await page.waitForFunction((was) => { const t = (document.querySelector('.earlier.later .earlier-count') || { textContent: '' }).textContent; return Number(t.replace(/\D/g, '')) < was; }, laterBefore, { timeout: 30000 }).catch(() => {});
    await sleep(300);
    const afterLater = await turnsNow();
    const laterNow = Number(String(await laterText()).replace(/\D/g, ''));
    check(laterNow === laterBefore - 150 && afterLater.turns >= detached.turns + 140 && afterLater.first === detached.first && afterLater.nodes < 12000, 'I: "Show 150 later turns" draws 150 more below, the first turn drawn is the same', `${detached.turns} turns then ${afterLater.turns}; ${laterBefore} later turns not shown, then ${laterNow}`);
    const lastDrawn = await page.evaluate(() => { const t = [...document.querySelectorAll('#main > [id^="ex-"]')].pop(); return Number(t.id.slice(3)); });
    // "Your next" goes to the next message below the top of the screen, so it takes a few presses to pass the last one drawn (each press goes on to the next drawn one)
    await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
    await sleep(300);
    for (let press = 0; press < 12; press++) {
      await page.evaluate(() => document.getElementById('jump-next').click());
      await sleep(900);
      if (await page.evaluate((after) => Boolean(document.getElementById('ex-' + (after + 1))), lastDrawn)) break;
    }
    await sleep(600);
    const next = await page.evaluate((after) => { const t = document.querySelector('#main > [id^="ex-"]'); const el = document.getElementById('ex-' + (after + 1)); const r = el ? el.getBoundingClientRect() : null; return { first: Number(t.id.slice(3)), there: Boolean(el), visible: Boolean(r && r.bottom > document.getElementById('bar').offsetHeight && r.top < innerHeight), nodes: document.querySelectorAll('#main *').length }; }, lastDrawn);
    check(next.there && next.visible && next.nodes < 12000, '"Your next" beyond the last turn drawn draws the message after it and goes to it', `the last turn drawn was ${lastDrawn}; now it is drawn from turn ${next.first}, ${next.nodes} elements, in view: ${next.visible}`);
    await page.evaluate(() => document.querySelector('.earlier.later button:last-child').click());
    await sleep(1500);
    const back = await page.evaluate(() => ({ first: (document.querySelector('#main > [id^="ex-"]') || { id: '' }).id, later: document.querySelectorAll('.earlier.later').length, nodes: document.querySelectorAll('#main *').length, bottom: Math.round(window.scrollY + innerHeight) >= document.documentElement.scrollHeight - 8 }));
    check(back.first === 'ex-2850' && back.later === 0 && back.nodes < 10000 && back.bottom, 'I: "Go to the latest turn" draws the newest 150 again (turn 2850 first, no row below) and shows the end', JSON.stringify(back));
    await sheet(page, '02d-back-at-the-latest.png');
  }

  // ---------------------------------------------------------------- D. Send
  {
    const log = () => (fs.existsSync(world.log) ? fs.readFileSync(world.log, 'utf8').trim().split('\n') : []);
    const had = log().filter((l) => l.startsWith('PROMPT ')).length;
    await page.evaluate(() => { const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find((x) => /crew-1$/.test(x.text)); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); });
    await page.waitForFunction(() => document.title.startsWith('crew-1'), null, { timeout: 15000 }).catch(() => {});
    await sleep(800);
    const dock = await page.evaluate(() => { const d = document.getElementById('dock'); return d && !d.hidden ? d.innerText.replace(/\s+/g, ' ') : ''; });
    check(/To crew-1/.test(dock), 'D: the message box names the picked pane', dock.slice(0, 80));
    await page.fill('#dock-text', 'hello from the phone');
    await sleep(300);
    await page.screenshot({ path: path.join(shots, '03-before-send.png') });
    await page.click('#dock-send');
    // Send holds the message for the Undo window first (a few seconds), then types it.
    // (it empties the pane's input box with 25 calls to Herdr first, each a process the lab starts)
    for (let i = 0; i < 360 && log().filter((l) => l.startsWith('PROMPT ')).length === had; i++) await sleep(500);
    const prompts = log().filter((l) => l.startsWith('PROMPT ')).slice(had);
    check(prompts.length === 1 && /^PROMPT demo w3:p1 .*hello from the phone/.test(prompts[0]), 'D: Send types the message into the picked pane (crew-1, w3:p1) and nowhere else', prompts.join(' / ') || 'nothing was sent');
    const keys = log().filter((l) => l.startsWith('KEYS ')).slice(-3);
    check(keys.every((l) => l.startsWith('KEYS demo w3:p1 ')), 'D: the keys that empty the box went to that pane only', keys.join(' / '));
    await sleep(1200);
    await page.screenshot({ path: path.join(shots, '04-after-send.png') });
  }
  await ctx.close();

  // ---------------------------------------------------------------- E. the reload after the phone ended a page
  {
    ctx = await context(true);
    page = await ctx.newPage();
    await signIn(page);
    const g = mark();
    await from(page, 'page');  // another site, no Referer, and the Strict cookie stays back: what the log shows for the reload
    const refusal = since(g, /Guard: refused/);
    const text = await words(page);
    check(/needs your sign-in again/.test(text) && /closed the page to free memory/.test(text) && !/another site/.test(text), 'E: the reload (cross-site, no Referer, no cookie) is refused with the new words', text);
    check(refusal.length === 1 && /\(403 Cross-site request refused\)/.test(refusal[0]) && /sec-fetch-site=cross-site sec-fetch-mode=navigate sec-fetch-dest=document sec-fetch-user=(?:-|\?1) cookie=no/.test(refusal[0]) && !/referer-origin/.test(refusal[0]), 'E: the log line is the one the phone\'s reload leaves: cross-site, navigate, document, no cookie, no Referer', refusal.join(' | '));
    check((await page.locator('a').count()) === 1 && (await page.locator('a.button').getAttribute('href')) === SECURE + LAUNCH, 'E: one button, and it goes to the launch address', await page.locator('a').count() + ' link(s)');
    await sheet(page, '05-reload-refused-light.png', 'light');
    await sheet(page, '05-reload-refused-dark.png', 'dark');
    await page.emulateMedia({ colorScheme: 'light' });
    const g2 = mark();
    await page.click('a.button');
    await ready(page).catch(() => {});
    check(page.url().startsWith(SECURE + LITE) && (await page.locator('#bar').count()) > 0 && since(g2, /Guard: refused/).length === 0, 'E: the button leads back to the lite page, signed in, with no new refusal', page.url());
    const loads2 = since(g2, /Page load:/);
    check(loads2.length === 2 && /launch .* sec-fetch-site=same-origin signed-in=yes/.test(loads2[0]) && /live\/index\.html .* sec-fetch-site=same-origin signed-in=yes/.test(loads2[1]), 'E: the log: the button\'s launch page and then the lite page, both from the reader\'s own page and signed in', loads2.join(' | '));
    // A link from a page that sends its origin as a Referer is a link from another page, and says so.
    const g3 = mark();
    await from(page, 'page', '/ref');
    const withReferer = since(g3, /Guard: refused/);
    const text3 = await words(page);
    check(/Opened from another page/.test(text3) && !/sign-in again/.test(text3) && withReferer.length === 1 && /referer-origin=http:\/\/(?:127\.0\.0\.1|localhost):/.test(withReferer[0]), 'E: a link from a page that sends a Referer keeps the old words, and the log names the page\'s origin', withReferer.join(' | ') + ' || ' + text3);
    // The other pages from another site: refused as before, the lite page's address included.
    for (const id of ['live']) {
      const g4 = mark();
      await from(page, id);
      const r = since(g4, /Guard: refused/);
      check(r.length === 1 && r[0].includes(LITE) && /sec-fetch-site=cross-site/.test(r[0]), `E: the lite page's address from another site is refused as the full page's is`, r.join(' | '));
    }
    await ctx.close();
  }

  // ---------------------------------------------------------------- F. the laptop keeps the full page
  {
    // A tab typing the laptop's address: node's fetch sets its own Sec-Fetch-Mode, so the request is made by hand with the headers a tab sends.
    const get = (target) => new Promise((resolve, reject) => {
      http.get({ host: 'localhost', port, path: target, headers: { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' } }, (res) => {
        let size = 0; let head = '';
        res.on('data', (c) => { size += c.length; if (head.length < 4e6) head += c; });
        res.on('end', () => resolve({ status: res.statusCode, size, location: res.headers.location }));
      }).on('error', reject);
    });
    const full = await get(PAGE);
    check(full.status === 200 && full.size > 1e6, 'F: the laptop\'s own address still serves the full page, not a redirect', `${full.status}, ${(full.size / 1e6).toFixed(1)} MB`);
    const lite = await get(LITE);
    check(lite.status === 200, 'F: and the lite page, as before (a Conn column)', String(lite.status));
    // The laptop's lite page (a Conn column, a tab on localhost) draws every turn: no number in its tag and no row.
    const lap = await browser.newContext({ ...profile });
    const laptop = await lap.newPage();
    await laptop.goto(`http://localhost:${port}${LITE}#s=${live.conversations.find((c) => c.pane && c.pane.label === 'crew-2').id}`);
    await laptop.waitForFunction(() => document.querySelectorAll('#main > [id^="ex-"]').length > 200, null, { timeout: 180000 }).catch(() => {});
    await sleep(1500);
    const all = await laptop.evaluate(() => ({ tag: (document.querySelector('meta[name="reader-turns"]') || { content: null }).content, turns: document.querySelectorAll('#main > [id^="ex-"]').length, row: document.querySelectorAll('.earlier').length }));
    check(all.tag === '' && all.row === 0 && all.turns >= 2900, 'F: the laptop\'s lite page draws every turn of the same conversation (no number in its tag, no row)', JSON.stringify(all));
    await lap.close();
  }

  other.close();
  await browser.close();
  server.kill();
  for (const pid of Object.values(world.pids || {})) { try { process.kill(pid); } catch (e) { /* gone */ } }
  const failed = results.filter((r) => !r.ok).length;
  if (failed && trouble.length) process.stdout.write('page trouble in the first window: ' + trouble.slice(0, 12).join(' | ') + '\n');
  process.stdout.write(`\n${results.length - failed} passed, ${failed} failed\n`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
