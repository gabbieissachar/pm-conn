#!/usr/bin/env node
'use strict';

// A link in a reply that names the reader's own address, on a phone, in a real browser (Playwright). By hand, not part of `node --test`
// (it needs Playwright and its browsers, which the repo does not carry):
//
//   PLAYWRIGHT_PATH=<folder with node_modules/playwright> node setup/transcript-reader/e2e/reply-address-check.js <scratch folder> [screenshots folder]
//   ENGINE=chromium to run it in Chromium (Pixel 7 profile) instead of WebKit (iPhone profile, 390 px wide)
//
// The reader is the lab (pane_lab.py: made-up session logs under a scratch HOME, a copy of this reader's code with its own out/, a fake Herdr) on
// spare ports, with the phone's two listeners (a plain one at http://127.0.0.1:<n> and a TLS one at https://localhost:<n>, a scratch certificate and
// passcode): to a browser they are two different sites, as the phone's Tailscale address and its *.ts.net name are. crew-1's latest reply carries
// links to the reader's own address in each form message_link.py writes, and two that must stay ordinary links. It checks:
//   - on the plain-address page, a link naming the https address switches the page to that conversation in place (the page is not loaded again:
//     a marker on window survives), opens no tab, and the server's log has no refusal; the same for a message address (&m=), for the plain address
//     and for localhost, from the https page; Back keeps the conversation left and its scroll place in the history entry;
//   - a link to another site still opens in its own tab (one to the lite page, on the lite page, switches in place);
//   - a genuine link on a page of another site to the reader's address is still refused (403, the page that says why, one log line saying
//     cross-site, navigate, document and the origin of the page the link was on), and the refusal page's own link opens the reader.
// Nothing real is touched: no owner's session log, Herdr, port or passcode.

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { spawn, execFileSync } = require('child_process');

const PLAYWRIGHT = process.env.PLAYWRIGHT_PATH;
if (!PLAYWRIGHT) { process.stderr.write('Set PLAYWRIGHT_PATH to a folder with node_modules/playwright (and its browsers installed).\n'); process.exit(2); }
const { webkit, chromium, devices } = require(path.join(PLAYWRIGHT, 'node_modules', 'playwright'));
const READER = path.resolve(__dirname, '..');
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-reply-address-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const CHROMIUM = process.env.ENGINE === 'chromium';
const PAGE = '/setup/transcript-reader/out/prototype.html';
const LITE = '/setup/transcript-reader/out/live/index.html';  // where the phone's listeners send the phone (and where the refusal page's own link goes)
const PASSCODE = 'scratch passcode 1234';
const CREW1 = 'c4e70000-0001-4000-8000-000000000001';
const CREW3 = 'c4e70000-0003-4000-8000-000000000003';
const CREW4 = 'c4e70000-0004-4000-8000-000000000004';
const CREW5 = 'c4e70000-0005-4000-8000-000000000005';
const results = [];
const check = (ok, what, detail = '') => { results.push({ ok: Boolean(ok), what, detail }); process.stdout.write(`${ok ? 'PASS' : 'FAIL'}  ${what}${detail ? '  ' + detail : ''}\n`); };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

// The reader server of the lab, as a child so its log (the Guard lines) is a file.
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
  const [port, plain, secure] = [await freePort(), await freePort(), await freePort()];
  const SECURE = `https://localhost:${secure}`;
  const PLAIN = `http://127.0.0.1:${plain}`;
  const links = [
    `Switch with a link: [crew-3 over https](${SECURE}${PAGE}#s=${CREW3}) and [a message in crew-3 over https](${SECURE}${PAGE}#s=${CREW3}&m=u-crew-3-2).`,
    `[crew-4 over the plain tailnet address](${PLAIN}${PAGE}#s=${CREW4}), [crew-5 over loopback](http://localhost:${port}${PAGE}#s=${CREW5}).`,
    `[another site that looks the same](https://example.invalid${PAGE}#s=${CREW3}) and [the lite page on this host](${SECURE}/setup/transcript-reader/out/live/index.html#s=${CREW3}).`,
  ].join('\n\n');
  const world = JSON.parse(execFileSync('python3', [path.join(__dirname, 'pane_lab.py'), folder], { encoding: 'utf8', timeout: 240000, env: { ...process.env, LAB_LINKS: links } }).trim().split('\n').pop());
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
  const guardLines = () => fs.readFileSync(logFile, 'utf8').split('\n').filter((l) => /Guard:/.test(l));
  const mark = () => guardLines().length;
  const since = (n) => guardLines().slice(n).map((l) => l.replace(/^\S+ /, ''));

  const browser = await (CHROMIUM ? chromium : webkit).launch();
  const ctx = await browser.newContext({ ...(CHROMIUM ? devices['Pixel 7'] : { ...devices['iPhone 15'], viewport: { width: 390, height: 844 } }), ignoreHTTPSErrors: true });
  process.stdout.write(`engine: ${CHROMIUM ? 'Chromium, Pixel 7 profile' : 'WebKit, iPhone profile (390 px)'}; plain ${PLAIN}, https ${SECURE}\n`);

  const signIn = async (page, origin) => {
    await page.goto(origin + PAGE);
    await page.waitForSelector('#p');
    await page.fill('#p', PASSCODE);
    await Promise.all([page.waitForURL(origin + PAGE + '**', { timeout: 15000 }).catch(() => {}), page.click('#b')]);
    await page.waitForSelector('#bar', { timeout: 20000 });
  };
  const openCrew1 = async (page, origin) => {
    await page.goto(`${origin}${PAGE}#s=${CREW1}`);
    await page.waitForSelector('#bar', { timeout: 20000 });
    await page.waitForSelector(`a[href*="${PAGE}#s="]`, { timeout: 20000 });
    await page.evaluate(() => { window.__m = 'same-document'; });
  };
  const state = (page) => page.evaluate(() => ({ hash: location.hash, picked: (document.querySelector('select[name=session]') || {}).value || null, marker: window.__m || null, url: location.origin + location.pathname,
    sideways: document.documentElement.scrollWidth > document.documentElement.clientWidth, linked: document.querySelectorAll('.is-linked').length }));
  const tap = async (page, text) => {
    await page.bringToFront();
    const link = page.locator('a', { hasText: text }).first();
    await link.scrollIntoViewIfNeeded();
    const opened = ctx.waitForEvent('page', { timeout: 10000 }).catch(() => null);
    await link.click();
    const tab = await opened;
    if (tab) { await tab.waitForLoadState('domcontentloaded').catch(() => {}); await sleep(500); } else await sleep(1200);
    return tab;
  };
  const wordsOf = (page) => page.evaluate(() => document.body.innerText.replace(/\s+/g, ' ').slice(0, 160)).catch(() => '(no page)');

  // ---------------------------------------------------------------- A. the page on the plain address, a link naming the https address
  {
    const page = await ctx.newPage();
    await signIn(page, PLAIN);
    await openCrew1(page, PLAIN);
    await page.screenshot({ path: path.join(shots, '01-plain-page-reply-links.png') });
    const g = mark();
    const tab = await tap(page, 'crew-3 over https');
    const st = await state(page);
    check(!tab && since(g).length === 0, 'A: a link in a reply naming the https address, tapped on the plain-address page, opens no tab and is not refused', tab ? await wordsOf(tab) : since(g).join(' | '));
    check(st.marker === 'same-document' && st.picked === CREW3 && !st.sideways, 'A: the page switches to crew-3 in place (not loaded again), with no sideways scroll', JSON.stringify(st));
    await page.screenshot({ path: path.join(shots, '02-plain-page-after-switch.png') });
    if (tab) await tab.close();
    await page.close();
  }

  // ---------------------------------------------------------------- B. the page on the https address, every kind of link
  {
    const page = await ctx.newPage();
    await signIn(page, SECURE);
    await openCrew1(page, SECURE);
    for (const [text, want, back] of [['crew-3 over https', CREW3, true], ['the lite page on this host', CREW3, false], ['a message in crew-3 over https', CREW3, false], ['crew-4 over the plain tailnet address', CREW4, false], ['crew-5 over loopback', CREW5, false]]) {
      const g = mark();
      const tab = await tap(page, text);
      const st = await state(page);
      check(!tab && since(g).length === 0 && st.marker === 'same-document' && st.picked === want, `B: "${text}" switches this page in place (no tab, no refusal, the page not loaded again)`, tab ? await wordsOf(tab) : JSON.stringify(st));
      if (text.startsWith('a message')) {
        await sleep(300);
        check((await state(page)).linked >= 1, 'B: a message address lands on its message (outlined)');
        await page.screenshot({ path: path.join(shots, '03-https-page-message-address.png') });
      }
      if (back) {
        await page.goBack(); await sleep(500);
        const kept = await page.evaluate(() => (history.state && history.state.refBack) || null);
        check(kept && kept.session === CREW1 && typeof kept.y === 'number', 'B: Back keeps the conversation left and its scroll place in the history entry', JSON.stringify(kept));
      }
      if (tab) await tab.close();
      await openCrew1(page, SECURE);
    }
    const other = await tap(page, 'another site that looks the same');
    check(Boolean(other), 'B: a link to another site opens in its own tab, not in place');
    if (other) await other.close();
    // A click with a modifier key is the browser's own (a new tab or window, where the browser has them), so the page does not take it.
    {
      await page.bringToFront();
      const link = page.locator('a', { hasText: 'crew-3 over https' }).first();
      await link.scrollIntoViewIfNeeded();
      const opened = ctx.waitForEvent('page', { timeout: 3000 }).catch(() => null);
      await link.click({ modifiers: [CHROMIUM ? 'Control' : 'Meta'] });
      const tab = await opened;
      await sleep(500);
      const st = await state(page);
      check(st.picked === CREW1 && st.marker === 'same-document', 'B: a click with a modifier key is not taken by the page (this page stays on crew-1)', `${JSON.stringify(st)}${tab ? ' (the browser opened a tab)' : ''}`);
      if (tab) await tab.close();
    }
    await page.close();
  }

  // ---------------------------------------------------------------- C. the guard: a genuine link on a page of another site is still refused
  {
    const origin = await new Promise((resolve) => {
      const srv = http.createServer((req, res) => {
        res.writeHead(200, { 'Content-Type': 'text/html' });
        res.end(`<!doctype html><title>Another site</title><meta name="viewport" content="width=device-width"><body><p><a id="s" href="${SECURE}${PAGE}#s=${CREW3}">reader (https)</a></p><p><a id="b" target="_blank" rel="noopener noreferrer" href="${SECURE}${PAGE}#s=${CREW3}">reader (new tab)</a></p><p><a id="p" href="${PLAIN}${PAGE}">reader (plain)</a></p>`);
      }).listen(0, '127.0.0.1', () => resolve(srv));
    });
    const cross = `http://127.0.0.1:${origin.address().port}`;
    const page = await ctx.newPage();
    // The other page is on 127.0.0.1: a different site from the https address (localhost), and the same site as the plain address (127.0.0.1, another port).
    for (const [id, what, listener, site, referer] of [['s', 'same tab, https address', 'tailnet-https', 'cross-site', true], ['b', 'new tab with no referrer, https address', 'tailnet-https', 'cross-site', false],
      ['p', 'same tab, plain address: the same site, another port', 'tailnet', 'same-site', true]]) {
      const g = mark();
      await page.goto(cross + '/');
      const opened = ctx.waitForEvent('page', { timeout: 5000 }).catch(() => null);
      await page.click('#' + id);
      const tab = id === 'b' ? await opened : null;
      const target = tab || page;
      await target.waitForLoadState('domcontentloaded').catch(() => {}); await sleep(600);
      const lines = since(g);
      // A link with a Referer, or from the same site, says it was a link; a load with no Referer and no cookie (a new tab with no referrer) is read as a browser's reload and says so.
      check((referer || site === 'same-site' ? /Opened from another page/ : /needs your sign-in again/).test(await wordsOf(target)) && lines.length === 1 && /\(403 Cross-site request refused\)/.test(lines[0]) && lines[0].includes(` on ${listener} `)
        && lines[0].includes(`sec-fetch-site=${site} sec-fetch-mode=navigate sec-fetch-dest=document`) && (referer ? lines[0].includes(` referer-origin=${cross} sec-fetch-user=`) : !/referer-origin/.test(lines[0])) && / cookie=(yes|no) ua=Mozilla\/5\.0_/.test(lines[0]),
      `C: a link on a page of another site (${what}) is still refused: the page that says why, one log line (${site}, navigate, document${referer ? ", the page's origin" : ', no referrer to name'})`, lines[0] || '(no refusal)');
      if (id === 'b') await target.screenshot({ path: path.join(shots, '04-refusal-page.png') });
      if (tab) await tab.close();
    }
    await page.goto(cross + '/'); await page.click('#s'); await page.waitForSelector('a.go', { timeout: 8000 });
    await page.click('a.go'); await page.waitForURL(SECURE + LITE + '**', { timeout: 15000 }).catch(() => {});
    await page.waitForSelector('#bar', { timeout: 20000 }).catch(() => {});
    const st = await state(page).catch(() => ({}));
    check(st.url === SECURE + LITE && (await page.locator('#bar').count()) > 0, 'C: the refusal page\'s own link opens the reader (the lite page), signed in', JSON.stringify(st));
    origin.close();
    await page.close();
  }

  await browser.close();
  server.kill();
  for (const pid of Object.values(world.pids || {})) { try { process.kill(pid); } catch (e) { /* gone */ } }
  const failed = results.filter((r) => !r.ok).length;
  process.stdout.write(`\n${results.length - failed} passed, ${failed} failed\n`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
