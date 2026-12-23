#!/usr/bin/env node
'use strict';

// A phone opens a long conversation on its newest turns, in a real browser (chrome-devtools-axi). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/partial-load-check.js <new scratch folder> [screenshots folder]       (EXCHANGES=<n>: turns of the lab's long conversation, default 900)
//
// Why (the owner, 2026-11-28): a phone over the tailnet was slow to open a conversation. The phone reads over a Tailscale relay that moves little,
// and the lite page loaded every turn of the conversation it opened (2 to 14 MB built, 0.45 to 2.3 MB compressed on the owner's data) to draw the newest 150. A long conversation now has a
// second, smaller object beside it (build_prototype, "The newest object": its newest turns in full and every older turn as a skeleton), which a phone's page loads first and the page
// asks the whole object for only when something needs the older turns' words (README, "A phone loads the newest turns first").
//
// A lab copy of the reader on its own port with a fake Herdr (never a real pane, never the owner's server), one conversation of EXCHANGES turns of the owner's weight (a few steps with output and
// a reply of a few paragraphs each, about 6 KB built). The page is opened at 390 px with the phone's window (`?turns=150`; the phone's listener writes the same number into the page):
//   A. the object it asks for is the newest one, never the whole one, and it is a fraction of the whole one's size; the newest turns are drawn, and a row says how many are not loaded;
//   B. the line under the picker (turns, from you, wake-ups, need you) and the task menu's counts are what the page says with the whole object (the laptop's page: `?turns=0`);
//   C. the row loads the rest, draws the turns the window then reaches and keeps the turn that was on screen where it was; the request is the whole object, once;
//   D. the search, "Your previous" at the first turn drawn, the Pins and Queue panels, the Documents tab and a message link to an old turn each load the rest first and then work;
//   E. a new turn written while the page holds the newest turns is taken as the newest object again (not the whole one) and shows; once the rest was loaded, a new turn is taken as the whole object;
//   F. the laptop's page (`?turns=0`, as a Conn column) asks for the whole object and never the newest one;
//   G. a conversation too short to have a newest object opens as before.
// Nothing real is touched: no owner's session log, Herdr, port or passcode.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile, execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-partial-load-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const SESSION = process.env.CHROME_DEVTOOLS_AXI_SESSION || 'reader-partial-load-check';
process.env.LAB_FILLERS = process.env.LAB_FILLERS || '4';
const { check, axi, startLab, finish, sleep } = make('reader-partial-load-check');
const iso = (at) => new Date(at).toISOString();
const uuid = () => crypto.randomUUID();

// A script run in the browser tab (the tool takes a script on its standard input, which has no length limit as an `eval` argument has); its console output, parsed.
function run(script) {
  const out = execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 180000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
  const line = out.trim().split('\n').pop();
  try { return JSON.parse(line); } catch (e) { throw new Error('no result: ' + out.slice(-300)); }
}

const para = (n, k) => `Paragraph ${n} of the reply: the retry job follows the refund rule, and the webhook handler checks the signature before it writes. ${'More words of the same kind to give the reply a realistic weight. '.repeat(k)}`;
function exchange(at, n, cwd) {
  const out = [{ type: 'user', uuid: uuid(), timestamp: iso(at), cwd, message: { role: 'user', content: `Question ${n}: please check the retry job and say what changes. ${'Context of the question. '.repeat(10)}` } }];
  for (let k = 0; k < 5; k += 1) {
    const id = `t${n}-${k}`;
    out.push({ type: 'assistant', timestamp: iso(at + 1000 + k * 500), cwd, message: { role: 'assistant', content: [{ type: 'text', text: `Working note ${k} of turn ${n}.` }, { type: 'tool_use', id, name: 'Bash', input: { command: `grep -n retry src/job${k}.js | head -20`, description: `Look at job ${k}` } }] } });
    out.push({ type: 'user', timestamp: iso(at + 1200 + k * 500), cwd, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'src/retry.js:12: const retry = 3;\n'.repeat(12) }] } });
  }
  out.push({ type: 'assistant', timestamp: iso(at + 9000), cwd, message: { role: 'assistant', content: [{ type: 'text', text: [para(n, 6), para(n + 1, 6), '- one\n- two\n- three', para(n + 2, 4)].join('\n\n') }] } });
  return out;
}

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const started = await startLab(folder, {});
  const { lab, port, stop, outDir } = started;
  const sid = lab.crew[0];
  const logFile = path.join(lab.home, '.claude', 'projects', '-lab-crew-1', `${sid}.jsonl`);
  const total = Number(process.env.EXCHANGES || 900);
  const t0 = Date.now() - total * 40000;
  let records = [];
  for (let n = 0; n < total; n += 1) records = records.concat(exchange(t0 + n * 40000, n, '/lab/crew-1'));
  fs.writeFileSync(logFile, records.map((r) => JSON.stringify(r) + '\n').join(''));
  let turn = total;
  const append = () => { fs.appendFileSync(logFile, exchange(Date.now(), turn, '/lab/crew-1').map((r) => JSON.stringify(r) + '\n').join('')); turn += 1; };
  const base = `http://localhost:${port}`;
  // curl, not fetch: Node's fetch sends `sec-fetch-mode: cors`, for which the server does not fill the page's token in (a browser's navigation and curl get it).
  const curl = (argv) => new Promise((resolve) => execFile('curl', ['-s', '--max-time', '120', ...argv], { maxBuffer: 1 << 28 }, (e, out) => resolve(e ? '' : String(out))));
  let token;
  for (let i = 0; i < 60 && !token; i += 1) {
    token = ((await curl([`${base}/setup/transcript-reader/out/live/index.html`])).match(/name="reader-token" content="([^"]*)"/) || [])[1];
    if (!token) await sleep(2000);
  }
  const sync = () => curl(['-X', 'POST', '-H', `x-transcript-reader-token: ${token}`, '-H', 'content-type: application/json', '-H', `origin: ${base}`, '-d', '{}', `${base}/api/transcript-reader/sync`]);
  const live = path.join(outDir, 'live');
  const index = () => { try { return JSON.parse(fs.readFileSync(path.join(live, 'index.json'), 'utf8')); } catch (e) { return { conversations: [] }; } };
  const entry = () => index().conversations.find((c) => c.id === sid) || {};
  const built = () => { try { return fs.statSync(path.join(live, 's', `${sid}.json`)).size; } catch (e) { return 0; } };
  const waitFor = async (test, what, seconds = 240) => { for (let i = 0; i < seconds / 3; i += 1) { await sync(); if (test()) return true; await sleep(3000); } check(false, what); return false; };
  if (!await waitFor(() => built() > 2e6 && entry().newest && entry().turns >= total, 'the lab builds the long conversation and its newest object')) return finish(stop);
  const whole = built(), newest = fs.statSync(path.join(live, 'n', `${sid}.json`)).size;
  process.stdout.write(`      conversation of ${entry().turns} turns: whole object ${(whole / 1e6).toFixed(2)} MB, newest object ${(newest / 1e6).toFixed(2)} MB from turn ${entry().newest.from}\n`);
  check(newest * 3 < whole, 'the newest object is under a third of the whole one', `${(newest / 1e6).toFixed(2)} MB against ${(whole / 1e6).toFixed(2)} MB`);

  const lite = (query) => `${base}/setup/transcript-reader/out/live/index.html?${query}`;
  const tab = (url) => `
    const wanted = ${JSON.stringify(url)};
    await page.open(wanted.replace('#', '&r=' + Math.random().toString(36).slice(2) + '#'));
    await page.eval(() => { localStorage.setItem('tr-live-follow', '0'); return 1; });
    await page.open(wanted.replace('#', '&r=' + Math.random().toString(36).slice(2) + '#'));
    await page.wait('#main [id^="ex-"]', 60000);
    await page.wait(700);`;
  const probe = `({
    turns: document.querySelectorAll('#main > [id^="ex-"]').length, first: Number(((document.querySelector('#main > [id^="ex-"]') || {}).id || 'ex-0').slice(3)),
    last: Number(([...document.querySelectorAll('#main > [id^="ex-"]')].pop() || { id: 'ex-0' }).id.slice(3)),
    earlier: ((document.querySelector('#main .earlier') || {}).innerText || '').replace(/\\n/g, ' / '),
    summary: ([...document.querySelectorAll('.summary')].pop() || { innerText: '' }).innerText,
    objects: performance.getEntriesByType('resource').filter(e => /\\/live\\/[sn]\\/[0-9a-f-]+\\.json/.test(e.name)).map(e => e.name.split('/').slice(-2).join('/').slice(0, 2) + ':' + e.transferSize),
  })`;
  const kinds = (objects) => objects.map((o) => o.slice(0, 1));

  axi('open', 'about:blank'); axi('emulate', '--viewport', '390x844x2,mobile,touch');
  // ---- A, B, F: the first look, and what the whole object says
  const phone = run(`${tab(lite(`turns=150#s=${sid}`))}
    console.log(JSON.stringify(await page.eval(() => (${probe}))));`);
  check(JSON.stringify(kinds(phone.objects)) === '["n"]', 'A. the page asks for the newest object and not the whole one', phone.objects.join(' '));
  check(phone.turns > 0 && phone.last === entry().turns - 1 && phone.first >= entry().newest.from, 'A. the newest turns are drawn, from the first turn the newest object holds to the last of the conversation', `turns ${phone.first}..${phone.last} of ${entry().turns}`);
  check(/turns before this are not loaded/.test(phone.earlier) && phone.earlier.includes(entry().newest.from.toLocaleString()), 'A. a row says how many turns are not loaded', phone.earlier);
  const bytes = Number(phone.objects[0].split(':')[1]);
  check(bytes > 0 && bytes * 3 < whole, 'A. what came over the wire for it is under a third of the whole object\'s size', `${bytes} bytes`);
  const laptop = run(`${tab(lite(`turns=0#s=${sid}`))}
    console.log(JSON.stringify(await page.eval(() => (${probe}))));`);
  check(JSON.stringify(kinds(laptop.objects)) === '["s"]' && laptop.turns > phone.turns, 'F. the laptop\'s page asks for the whole object and never the newest one, and draws every turn', laptop.objects.join(' ') + ` turns drawn ${laptop.turns}`);
  check(laptop.summary === phone.summary && phone.summary.includes(`${entry().turns} turns`), 'B. the line under the picker is what the whole object gives', `${phone.summary} | ${laptop.summary}`);
  const tasks = (query) => run(`${tab(lite(`${query}#s=${sid}`))}
    console.log(JSON.stringify(await page.eval(() => { const b = [...document.querySelectorAll('#controls button')].find(b => /By task/.test(b.innerText)); if (b) b.click(); const m = document.querySelector('#task-menu, .task-menu, .taskmenu'); return { button: b ? b.innerText : null, menu: m ? m.innerText.slice(0, 300) : null }; })));`);
  const taskPhone = tasks('turns=150'), taskLaptop = tasks('turns=0');
  check(JSON.stringify(taskPhone) === JSON.stringify(taskLaptop), 'B. the task menu (or its absence, for a conversation with no tags) is the same', JSON.stringify(taskPhone).slice(0, 120));
  axi('screenshot', path.join(shots, 'partial-load-1-newest-turns.png'));

  // ---- C: the row loads the rest and keeps the place
  const row = run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { document.querySelector('#main .earlier button').click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify(await page.eval(() => (${probe}))));`);
  check(JSON.stringify(kinds(row.objects)) === '["n","s"]', 'C. the row asks for the whole object, once', row.objects.join(' '));
  check(row.first < phone.first && row.turns > phone.turns, 'C. the turns the window reaches are drawn above the ones that were', `first turn ${phone.first} -> ${row.first}`);
  const kept = run(`${tab(lite(`turns=150#s=${sid}`))}
    const marked = await page.eval(() => { const t = document.querySelector('#main > [id^="ex-"]'); window.__id = t.id; return { id: t.id, top: Math.round(t.getBoundingClientRect().top) }; });
    await page.eval(() => { document.querySelector('#main .earlier button').click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify({ marked, now: await page.eval(() => { const t = document.getElementById(window.__id); return t ? Math.round(t.getBoundingClientRect().top) : null; }) }));`);
  check(kept.now !== null && Math.abs(kept.now - kept.marked.top) <= 3, 'C. the turn that was on screen is where it was after the rest is loaded', `${kept.marked.id} top ${kept.marked.top} -> ${kept.now}`);
  axi('screenshot', path.join(shots, 'partial-load-2-after-the-row.png'));

  // ---- D: what needs the older turns' words loads them first
  const search = run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { document.getElementById('search-toggle').click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), open: !document.getElementById('search').hidden }))));`);
  check(JSON.stringify(kinds(search.objects)) === '["n","s"]' && search.open, 'D. the search loads the rest, then opens', search.objects.join(' '));
  const pins = run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { document.getElementById('pins-toggle').click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), open: Boolean(document.querySelector('#pins-panel .pins')) }))));`);
  check(JSON.stringify(kinds(pins.objects)) === '["n","s"]' && pins.open, 'D. the Pins panel loads the rest, then opens', pins.objects.join(' '));
  const queue = run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { document.getElementById('queue-toggle').click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), open: Boolean(document.querySelector('#queue-panel .pins')) }))));`);
  check(JSON.stringify(kinds(queue.objects)) === '["n","s"]' && queue.open, 'D. the Queue panel loads the rest, then opens', queue.objects.join(' '));
  const previous = run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { window.scrollTo(0, 0); return 1; });
    await page.wait(400);
    await page.eval(() => { [...document.querySelectorAll('#controls button')].find(b => /Your previous/.test(b.innerText)).click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), scrolled: Math.round(scrollY) }))));`);
  check(JSON.stringify(kinds(previous.objects)) === '["n","s"]' && previous.first < phone.first, '"Your previous" at the first turn drawn loads the rest and goes to the message before it', `first turn ${phone.first} -> ${previous.first}`);
  const docs = run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { [...document.querySelectorAll('[role=tab]')].find(t => /Documents/.test(t.innerText)).click(); return 1; });
    await page.wait(4000);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), tab: (document.querySelector('[role=tab][aria-selected=true]') || {}).innerText }))));`);
  check(JSON.stringify(kinds(docs.objects)) === '["n","s"]' && /Documents/.test(docs.tab), 'D. the Documents tab loads the rest', docs.objects.join(' '));
  const wholeObject = JSON.parse(fs.readFileSync(path.join(live, 's', `${sid}.json`), 'utf8'));
  const old = wholeObject.exchanges.findIndex((e, i) => i > 40 && i < entry().newest.from - 40 && e.uid && e.source === 'captain');
  const linked = (query) => run(`${tab(lite(`${query}#s=${sid}&m=${wholeObject.exchanges[old].uid}`))}
    await page.wait(3500);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), top: (() => { const t = document.getElementById('ex-${old}'); return t ? Math.round(t.getBoundingClientRect().top) : null; })(), mark: Boolean(document.querySelector('[data-msg^="${wholeObject.exchanges[old].uid}"]')) }))));`);
  const link = linked('turns=150'), linkLaptop = linked('turns=0');
  check(link.mark && link.top !== null && link.first <= old && link.last >= old && link.objects.every((o) => o.startsWith('s/')), 'D. a message link to an old turn loads the whole object at once and draws the message', `turn ${old} of ${link.first}..${link.last}; ${link.objects.join(' ')}`);
  check(link.top !== null && linkLaptop.top !== null && Math.abs(link.top - linkLaptop.top) <= 3, 'D. the message lands where it lands on the laptop\'s page', `${link.top} px from the top, ${linkLaptop.top} px on the laptop's page`);

  // A message link followed in place, to a turn the whole page would have drawn (inside its newest 150) but the page holds only as a skeleton: the rest loads, the turns are drawn again and the message is found.
  const near = wholeObject.exchanges.findIndex((e, i) => i >= entry().turns - 140 && i < entry().newest.from - 3 && e.uid && e.source === 'captain');
  const inPlace = near < 0 ? null : run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { location.hash = '#s=${sid}&m=${wholeObject.exchanges[near > 0 ? near : 0].uid}'; return 1; });
    await page.wait(4500);
    console.log(JSON.stringify(await page.eval(() => ({ ...(${probe}), top: (() => { const t = document.querySelector('[data-msg^="${wholeObject.exchanges[near > 0 ? near : 0].uid}"]'); return t ? Math.round(t.getBoundingClientRect().top) : null; })() }))));`);
  check(inPlace && inPlace.top !== null && inPlace.top > -300 && inPlace.top < 844 && inPlace.first <= near && JSON.stringify(kinds(inPlace.objects)) === '["n","s"]', 'D. a message link followed in place to a turn the page holds only as a skeleton loads the rest and lands on the message', inPlace ? `turn ${near} of ${inPlace.first}..${inPlace.last}, ${inPlace.top} px from the top; ${inPlace.objects.join(' ')}` : 'no such turn in the lab');

  // ---- E: a new turn, while the page holds the newest turns, and after the rest was loaded
  const arrives = async (what) => {
    const seen = entry().turns;
    append();
    if (!await waitFor(() => entry().turns > seen, `the lab builds ${what}`)) return null;
    for (let i = 0; i < 40; i += 1) {
      await sleep(1500);
      const now = run(`console.log(JSON.stringify(await page.eval(() => (${probe}))));`);
      if (now.last === entry().turns - 1) return now;
    }
    return null;
  };
  run(`${tab(lite(`turns=150#s=${sid}`))}
    await page.eval(() => { performance.clearResourceTimings(); return 1; });
    console.log(JSON.stringify({ ok: true }));`);
  const newer = await arrives('a new turn');
  check(newer && newer.objects.length > 0 && newer.objects.every((o) => o.startsWith('n/')) && newer.earlier.includes('not loaded'), 'E. a turn that arrives while the page holds the newest turns shows, and the page asked for the newest object again and never the whole one', newer ? newer.objects.join(' ') : 'it did not arrive');
  run(`await page.eval(() => { document.getElementById('search-toggle').click(); return 1; });
    await page.wait(3500);
    await page.eval(() => { performance.clearResourceTimings(); return 1; });
    console.log(JSON.stringify({ ok: true }));`);
  const newest2 = await arrives('another new turn');
  check(newest2 && newest2.objects.length > 0 && newest2.objects.every((o) => o.startsWith('s/')), 'E. once the rest was loaded, a new turn is taken as the whole object', newest2 ? newest2.objects.join(' ') : 'it did not arrive');

  // ---- G: a short conversation
  const short = lab.crew[1];
  const shortRun = run(`${tab(lite(`turns=150#s=${short}`))}
    console.log(JSON.stringify(await page.eval(() => (${probe}))));`);
  check(JSON.stringify(kinds(shortRun.objects)) === '["s"]' && shortRun.turns > 0, 'G. a conversation with no newest object opens on its whole object, as before', shortRun.objects.join(' '));
  finish(stop);
})().catch((e) => { process.stderr.write(String(e.stack || e) + '\n'); process.exit(1); });
