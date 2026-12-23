#!/usr/bin/env node
'use strict';

// A reply that names a key an earlier reply asked links to that reply, in a real browser (chrome-devtools-axi). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/key-links-check.js <new scratch folder> [screenshots folder]
//
// the owner, 2026-11-28, on reminders of open keyed calls (keys like E1, F2).
// The build gives a reply that names a key an earlier reply asked as a keyed card `key_links` (the most recent such reply before it; build_prototype.link_key_mentions), and the page
// makes each such word of the reply's prose a link to that reply (template.html linkKeyRefs, keyrefs.js). In the conversation that showed the gap
// two later replies named E1-E3 and the names were plain text; this is a lab copy of the reader on its own port with a fake Herdr
// (never a real pane, never the owner's server) and a conversation of the same shape, read at 1280 px (the Mac) and 390 px (the phone), light and dark:
//   0  a reply that asks E1 and E2 (a table with a Key column, the shape the answer sheet reads)
//   1  a reply that names nothing
//   2  a reminder: "E1-E2 are open; answer E1=a"   -> E1 (twice) and E2 link to turn 0
//   3  a reply that asks E1 again and E3, and says "E2 is still open from before"  -> E2 links to turn 0; E1 and E3, which it asks, link nowhere
//   4  a reminder: "Open: E1, E2, E3"              -> E1 and E3 link to turn 3 (the most recent ask), E2 to turn 0
//   5  a reply with the keys only in a code span and a code block, and H2O                -> no link
//   A. the asking reply has no link in it; B. each mention links to the right reply (the address is the message link's, #s=...&m=...); C. a key a reply asks again links to no earlier ask;
//   D. a code span, a code block and a word that only looks like a key stay text; E. a click goes to the asking reply, outlined, and Back returns to where it was;
//   F. the same at 390 px and in the dark; nothing overflows sideways; G. the keys are not links in the laptop's page when the build did not give them (a page of a conversation with none).
// Nothing real is touched: no owner's session log, Herdr, port or passcode.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile, execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-key-links-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const SESSION = process.env.CHROME_DEVTOOLS_AXI_SESSION || 'reader-key-links-check';
process.env.LAB_FILLERS = process.env.LAB_FILLERS || '2';
const { check, axi, startLab, finish, sleep } = make('reader-key-links-check');
const iso = (at) => new Date(at).toISOString();
const uuid = () => crypto.randomUUID();

function run(script) {
  const out = execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 180000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
  const line = out.trim().split('\n').pop();
  try { return JSON.parse(line); } catch (e) { throw new Error('no result: ' + out.slice(-300)); }
}

const TABLE = (a, b) => `Two calls for you.\n\n| Key | Call | Recommended |\n|---|---|---|\n| ${a} | Which theme for the console? | \`dark\` |\n| ${b} | Which worker runs the lessons? | \`codex\` |\n\nAnswer as ${a}=...; ${b}=...`;
const REPLIES = [
  TABLE('E1', 'E2'),
  'Nothing new from me: the worker is still going.',
  'Jordan, your answers to E1-E2 (console theme and worker) are still open. Answer as E1=a and E2=b when you can.',
  `${TABLE('E1', 'E3')}\n\nE2 is still open from before.`,
  'Open now: E1, E2, E3. Nothing else waits on you.',
  'Run `git log E1` for the history.\n\n```\nE2 = 3\nE3\n```\n\nThe H2O sample and the A4 page are not keys.',
];

let stopLab = null;  // the lab's own stop, for a check that fails with an error
(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const started = await startLab(folder, {});
  const { lab, port, stop, outDir } = started;
  stopLab = stop;
  const sid = lab.crew[0];
  const logFile = path.join(lab.home, '.claude', 'projects', '-lab-crew-1', `${sid}.jsonl`);
  const t0 = Date.now() - 3 * 3600 * 1000;
  const records = [];
  REPLIES.forEach((reply, n) => {
    const at = t0 + n * 600000;
    records.push({ type: 'user', uuid: uuid(), timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'user', content: `Turn ${n}: status of the console theme?` } });
    records.push({ type: 'assistant', timestamp: iso(at + 5000), cwd: '/lab/crew-1', message: { role: 'assistant', content: [{ type: 'text', text: reply }] } });
  });
  fs.writeFileSync(logFile, records.map((r) => JSON.stringify(r) + '\n').join(''));
  const base = `http://localhost:${port}`;
  const curl = (argv) => new Promise((resolve) => execFile('curl', ['-s', '--max-time', '120', ...argv], { maxBuffer: 1 << 26 }, (e, out) => resolve(e ? '' : String(out))));
  let token;
  for (let i = 0; i < 60 && !token; i += 1) {
    token = ((await curl([`${base}/setup/transcript-reader/out/live/index.html`])).match(/name="reader-token" content="([^"]*)"/) || [])[1];
    if (!token) await sleep(2000);
  }
  const sync = () => curl(['-X', 'POST', '-H', `x-transcript-reader-token: ${token}`, '-H', 'content-type: application/json', '-H', `origin: ${base}`, '-d', '{}', `${base}/api/transcript-reader/sync`]);
  const live = path.join(outDir, 'live');
  const object = () => { try { return JSON.parse(fs.readFileSync(path.join(live, 's', `${sid}.json`), 'utf8')); } catch (e) { return null; } };
  let built = null;
  for (let i = 0; i < 80 && !built; i += 1) {
    await sync();
    const o = object();
    if (o && o.exchanges.some((e) => /Open now: E1, E2, E3/.test(e.reply || ''))) built = o;
    else await sleep(3000);
  }
  if (!built) { check(false, 'the lab builds the conversation'); return finish(stop); }
  const turns = built.exchanges.map((e, i) => ({ i, uid: e.uid, reply: e.reply, links: e.key_links || null })).filter((t) => REPLIES.some((r) => (t.reply || '').startsWith(r.slice(0, 20))));
  const at = (needle) => turns.find((t) => (t.reply || '').includes(needle));
  const ask0 = at('Which theme for the console?'), remind2 = at('your answers to E1-E2'), ask3 = at('E2 is still open from before'), remind4 = at('Open now: E1, E2, E3'), code5 = at('The H2O sample');
  const [t0uid, t3uid] = [ask0.uid, ask3.uid];
  check(JSON.stringify(ask0.links) === 'null' && JSON.stringify(remind2.links) === JSON.stringify({ E1: t0uid, E2: t0uid }), 'the build gave the reminder its links and the asking reply none', JSON.stringify(remind2.links));
  check(JSON.stringify(ask3.links) === JSON.stringify({ E2: t0uid }), 'the reply that asks E1 again links E2 to the first ask and E1 to nothing', JSON.stringify(ask3.links));
  check(JSON.stringify(remind4.links) === JSON.stringify({ E1: t3uid, E2: t0uid, E3: t3uid }) && code5.links === null, 'a key asked twice links to the most recent ask, and keys in code link nothing', JSON.stringify(remind4.links));

  const page = (w, query = '') => `${base}/setup/transcript-reader/out/live/index.html?${query}#s=${sid}`;
  const open = (url, viewport) => { axi('open', 'about:blank'); axi('emulate', '--viewport', viewport); axi('open', url); };
  const reading = (viewport, query) => {
    open(page(0, query), viewport);
    return run(`
      await page.wait('#main [id^="ex-"]', 60000); await page.wait(800);
      const out = await page.eval(() => {
        const sid8 = ${JSON.stringify(sid.slice(0, 8))};
        const card = (uid) => document.querySelector('[data-msg="' + uid + ':reply"]');
        const links = (uid) => { const c = card(uid); return c ? [...c.querySelectorAll('.md a.key-ref')].map(a => ({ text: a.textContent, href: a.getAttribute('href'), title: a.title })) : null; };
        const plain = (uid) => { const c = card(uid); return c ? c.querySelector('.md').innerText : null; };
        return { w: innerWidth, sw: document.documentElement.scrollWidth, ask0: links(${JSON.stringify(t0uid)}), remind2: links(${JSON.stringify(remind2.uid)}), ask3: links(${JSON.stringify(ask3.uid)}), remind4: links(${JSON.stringify(remind4.uid)}), code5: links(${JSON.stringify(code5.uid)}), text5: plain(${JSON.stringify(code5.uid)}), sid8 };
      });
      console.log(JSON.stringify(out));`);
  };
  const want = (uid) => `#s=${sid}&m=${uid}`;
  const verify = (r, where) => {
    check(r.ask0 && r.ask0.length === 0, `A. ${where}: the reply that asks the keys has no link in it`, JSON.stringify(r.ask0));
    check(JSON.stringify((r.remind2 || []).map((a) => [a.text, a.href])) === JSON.stringify([['E1', want(t0uid)], ['E2', want(t0uid)], ['E1', want(t0uid)], ['E2', want(t0uid)]]), `B. ${where}: "E1-E2" and "E1=a and E2=b" link each key to the reply that asked it, by the message link's address`, JSON.stringify((r.remind2 || []).map((a) => a.text + a.href.slice(-6))));
    check(JSON.stringify((r.ask3 || []).map((a) => [a.text, a.href])) === JSON.stringify([['E2', want(t0uid)]]), `C. ${where}: a reply that asks E1 and E3 again links its E2 to the first ask and nothing else`, JSON.stringify((r.ask3 || []).map((a) => a.text)));
    check(JSON.stringify((r.remind4 || []).map((a) => [a.text, a.href])) === JSON.stringify([['E1', want(t3uid)], ['E2', want(t0uid)], ['E3', want(t3uid)]]), `B. ${where}: a key asked twice links to the most recent ask`, JSON.stringify((r.remind4 || []).map((a) => a.text + a.href.slice(-6))));
    check(r.code5 && r.code5.length === 0 && /E1/.test(r.text5) && /H2O/.test(r.text5), `D. ${where}: a code span, a code block and H2O and A4 stay text`, JSON.stringify(r.code5));
    check(r.sw <= r.w + 1, `F. ${where}: nothing overflows sideways`, `${r.sw} of ${r.w}`);
  };
  const mac = reading('1280x900x1', 'turns=0');
  verify(mac, 'at 1280 px');
  axi('screenshot', path.join(shots, 'key-links-1-mac.png'));

  // ---- E: a click goes to the asking reply, outlined, and Back returns
  const click = run(`
    await page.eval(() => { window.scrollTo(0, document.documentElement.scrollHeight); return 1; });
    await page.wait(500);
    const before = await page.eval(() => ({ y: Math.round(scrollY), hash: location.hash, len: history.length, st: JSON.stringify(history.state) }));
    await page.eval(() => { const c = document.querySelector('[data-msg="${remind4.uid}:reply"]'); const a = [...c.querySelectorAll('.md a.key-ref')].find(a => a.textContent === 'E2'); a.click(); return 1; });
    await page.wait(1800);
    const landed = await page.eval(() => { const n = document.querySelector('[data-msg="${t0uid}:reply"]'); const r = n && n.getBoundingClientRect(); return { hash: location.hash, outlined: Boolean(document.querySelector('.is-linked')), top: r ? Math.round(r.top) : null, h: innerHeight, y: Math.round(scrollY) }; });
    await page.eval(() => { history.back(); return 1; });
    await page.wait(1800);
    const back = await page.eval(() => ({ y: Math.round(scrollY), hash: location.hash, len: history.length, st: JSON.stringify(history.state) }));
    console.log(JSON.stringify({ before, landed, back }));`);
  check(click.landed.top !== null && click.landed.top > -50 && click.landed.top < click.landed.h, 'E. a click on E2 in the last reminder goes to the reply that asked it and shows it', `top ${click.landed.top} of ${click.landed.h}`);
  check(click.landed.outlined, 'E. the asking reply is outlined for a moment, as a message link outlines it', JSON.stringify(click.landed));
  check(Math.abs(click.back.y - click.before.y) <= 30, 'E. Back returns to where the link was clicked', `${click.before.y} -> ${click.landed.y} -> ${click.back.y}`);

  // ---- F: the phone's width, and the phone's own window (the newest turns first), light and dark
  const phone = reading('390x844x2,mobile,touch', 'turns=150');
  verify(phone, 'at 390 px');
  axi('screenshot', path.join(shots, 'key-links-2-phone-light.png'));
  axi('emulate', '--viewport', '390x844x2,mobile,touch', '--color-scheme', 'dark'); await sleep(800);
  axi('screenshot', path.join(shots, 'key-links-3-phone-dark.png'));
  axi('emulate', '--viewport', '1280x900x1', '--color-scheme', 'dark'); await sleep(800);
  axi('screenshot', path.join(shots, 'key-links-4-mac-dark.png'));

  // ---- G: a conversation the build gave no links
  const other = lab.crew[1];
  open(`${base}/setup/transcript-reader/out/live/index.html?turns=0#s=${other}`, '1280x900x1');
  const none = run(`
    await page.wait('#main [id^="ex-"]', 60000); await page.wait(500);
    console.log(JSON.stringify(await page.eval(() => ({ links: document.querySelectorAll('#main .md a.key-ref').length, turns: document.querySelectorAll('#main [id^="ex-"]').length }))));`);
  check(none.turns > 0 && none.links === 0, 'G. a conversation that names no asked key has no key link', JSON.stringify(none));
  finish(stop);
})().catch((e) => { process.stderr.write(String(e.stack || e) + '\n'); try { if (stopLab) stopLab(); } catch (error) { /* gone already */ } process.exit(1); });
