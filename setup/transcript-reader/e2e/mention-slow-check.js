#!/usr/bin/env node
'use strict';

// The @ list of the message box when `fm-session list` is slow (it was about 20 s on a busy machine with 41 registered sessions, against the server's old
// 10 s bound), in a real browser (chrome-devtools-axi, real key presses), against a lab copy of the reader on its own port with a fake Herdr and a fake
// `fm-session` that sleeps for the seconds in <folder>/registered.delay before it lists (pane_lab.py; nothing real is read, typed or sent). By hand, not part
// of `node --test` (it needs chrome-devtools-axi and a Chrome, and takes about two minutes):
//
//   node setup/transcript-reader/e2e/mention-slow-check.js <scratch folder> [screenshots folder]
//   MENTION_SLOW_BEFORE=1 node ... mention-slow-check.js <folder> [shots]   (a reader that gives up after 10 s: only what the box shows, to see the bug)
//
// It checks, with a registry of 12 names and a registered "demo-..." session, and a reading that takes 12 s: that typing "the @demo" shows at once that the
// names are still being read (not an error); that the list then shows the demo session with no key pressed, once the reading is done; that only one reading
// ran; that the next @, after the reading is old, is answered at once from the list the page last had, and that a name registered meanwhile appears when the
// reading started behind it ends, again with no key pressed; and that @demo, @hidden (a word of the name) and @asting (a few letters inside a word) all find it.

const fs = require('fs');
const path = require('path');
const { make, sleep } = require('./axi');

process.env.LAB_REGISTERED = process.env.LAB_REGISTERED || '0';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-mention-slow-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const BEFORE = Boolean(process.env.MENTION_SLOW_BEFORE);
const { axi, ev, check, startLab, openPage, pick, finish } = make('reader-mention-slow-check');

const DEMO = 'demo-2026-11-19-demo-my-garden-paper-hidden-casting';   // 51 letters, as the session a person looked for
const INSTALL = [
  `window.__rows = () => [...document.querySelectorAll('#dock-mention-list li[role=option]')]; window.__box = () => document.getElementById('dock-text');
   window.__names = () => window.__rows().map(r => r.querySelector('.mname').textContent); return true;`,
  `window.__state = () => { const p = document.getElementById('dock-mention'), rows = window.__rows(); return { open: Boolean(p) && !p.hidden, n: rows.length, names: window.__names(), value: window.__box().value,
     empty: p ? (p.querySelector('.mention-empty') || {}).textContent || '' : '' }; }; return true;`,
];
const state = () => ev('return window.__state();');
const type = async (text, wait = 300) => { axi('type', text); await sleep(wait); };
const shot = (name) => axi('screenshot', path.join(shots, name));
const setBox = (text) => ev(`const b = window.__box(); b.focus(); b.value = ${JSON.stringify(text)}; b.setSelectionRange(b.value.length, b.value.length); b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const readingTimes = (lab) => { try { return fs.readFileSync(path.join(path.dirname(lab.registered), 'registered.calls'), 'utf8').split('\n').filter(Boolean).map(Number); } catch (e) { return []; } };
const readingsBegun = (lab) => readingTimes(lab).length;
const T0 = Math.floor(Date.now() / 1000);
const writeRegistry = (lab, extra) => {
  const rows = JSON.parse(fs.readFileSync(lab.registered, 'utf8')).filter((r) => !extra.some((e) => e.name === r.name));
  extra.forEach((e, n) => rows.push({ name: e.name, harness: 'claude', pid: 50000 + n, live: Boolean(e.live), pending: 0, cwd: `/lab/${e.name}`, name_source: 'explicit', wake: 'none' }));
  fs.writeFileSync(lab.registered, JSON.stringify(rows));
};
// What the list shows, every half second, until stop(s) is true or the seconds are up. Each sample: { t, open, n, empty, first }.
async function watch(seconds, stop) {
  const t0 = Date.now(), samples = [];
  while (Date.now() - t0 < seconds * 1000) {
    const s = state();
    samples.push({ t: Math.round((Date.now() - t0) / 100) / 10, open: s.open, n: s.n, empty: s.empty, first: s.names[0] || '', has: s.names });
    if (stop && stop(s)) break;
    await sleep(400);
  }
  return samples;
}
// The timeline, one line for each change of what the list says.
function story(samples) {
  const lines = []; let last = '';
  for (const s of samples) { const text = !s.open ? 'closed' : s.n ? `${s.n} rows, first ${s.first}` : `"${s.empty}"`; if (text !== last) lines.push(`t=${s.t}s ${text}`); last = text; }
  return lines.join(' | ');
}

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, stop } = await startLab(folder);
  try {
    writeRegistry(lab, [{ name: DEMO, live: false }]);
    fs.writeFileSync(path.join(folder, 'registered.delay'), '12');
    fs.writeFileSync(path.join(folder, 'registered.calls'), '');   // a folder used before has the readings of that run
    await openPage(page, '1000x900x1');
    pick('cp-calendar-search'); await sleep(900);
    INSTALL.forEach((code) => ev(code));
    check(JSON.parse(fs.readFileSync(lab.registered, 'utf8')).some((r) => r.name === DEMO), 'the lab registry has the demo session and the tool takes 12 s to list it');

    // ---- 1. the way it is seen: click into the box, type "the @demo"
    ev(`window.__box().focus(); return true;`);
    await type('the @demo', 300);
    const t0 = Date.now();
    let early = state();
    if (BEFORE) {
      const samples = await watch(22, (s) => s.n > 0 || /did not answer/.test(s.empty) && Date.now() - t0 > 10500);
      process.stdout.write(`before: ${story(samples)}\n`);
      const end = samples[samples.length - 1];
      shot('before-01-after-the-wait.png');
      check(/did not answer in time/.test(end.empty), 'before: after about 10 s the list says fm-session did not answer in time', JSON.stringify(end));
      check(!end.has.includes(DEMO), 'before: and the session starting with demo is not in it');
      await sleep(5000);   // the page asks again when a letter changes and the last answer is 4 s old: still no list, the tool needs 12 s and is stopped at 10
      await type('m', 300);
      const again = await watch(16, (s) => s.n > 0 || /did not answer/.test(s.empty));
      process.stdout.write(`before, one more letter: ${story(again)}\n`);
      check(!again[again.length - 1].has.includes(DEMO), 'before: asking again does not help: the tool is stopped each time before it can answer');
      return finish(stop);
    }

    check(early.open && (early.n === 0 ? /still reading|loading/i.test(early.empty) : true), 'the list is open at once, saying the names are being read (no error)', JSON.stringify({ n: early.n, empty: early.empty }));
    await watch(6, (s) => /Still reading/.test(s.empty));
    shot('after-00-still-reading.png');
    const samples = await watch(30, (s) => s.names.includes(DEMO));
    process.stdout.write(`after: ${story(samples)}\n`);
    const reading = samples.find((s) => s.open && s.n === 0);
    check(!samples.some((s) => /did not answer|could not/.test(s.empty)), 'while it reads, the list never says it failed');
    check(!reading || /still reading|loading/i.test(reading.empty), 'it says the names are being read', reading ? reading.empty : 'rows came at once');
    const found = samples[samples.length - 1];
    check(found.has[0] === DEMO && found.n === 1, 'the session starting with demo is in the list, the only one, with no key pressed', JSON.stringify({ t: found.t, has: found.has }));
    check(found.t > 8, 'and it came when the 12 s reading ended, not before (the reading was not cut short)', `${found.t} s after typing`);
    check(readingsBegun(lab) === 1, 'one reading ran, not one for each look at the list', String(readingsBegun(lab)));
    shot('after-01-found.png');
    axi('emulate', '--viewport', '330x800x1', '--color-scheme', 'light'); await sleep(600);
    const narrow = ev(`const p = document.getElementById('dock-mention').getBoundingClientRect(), n = document.querySelector('#dock-mention-list .mname'); return { open: !document.getElementById('dock-mention').hidden, left: Math.round(p.left), right: Math.round(p.right), vw: innerWidth, over: document.documentElement.scrollWidth > innerWidth, clipped: n ? n.scrollWidth > n.clientWidth : null };`);
    check(narrow.open && narrow.left >= 0 && narrow.right <= narrow.vw && !narrow.over, 'at 330 px the list with the long name stays inside the window, with no sideways scroll', JSON.stringify(narrow));
    shot('after-01b-found-330.png');
    axi('emulate', '--viewport', '1000x900x1', '--color-scheme', 'light'); await sleep(500);

    // ---- 2. other ways to look for it
    for (const [typed, what] of [['@hidden', 'a word of the name (hidden)'], ['@paper', 'a word in the middle (paper)'], ['@asting', 'letters inside a word (asting)']]) {
      setBox('the '); await type(typed, 600);
      const s = state();
      check(s.open && s.names.includes(DEMO), `${typed}: ${what} finds it`, JSON.stringify(s.names));
    }
    setBox('the '); await type('@DEMO', 600);
    check(state().names.includes(DEMO), '@DEMO: capital letters find it too');

    // ---- 3. a look at the list when the reading is old: answered at once from the list the page had, and the new reading comes in behind
    // The reading took 12 s, so the list is kept for about 24 s. 26 s on, it is old.
    setBox(''); await sleep(26000);   // (the list is shut: an open list asks the server again every few seconds, which would start the reading in this wait)
    const before = readingsBegun(lab);
    writeRegistry(lab, [{ name: DEMO, live: false }, { name: 'newcomer-lab', live: true }]);
    setBox(''); await sleep(200);
    const markAt = ev(`return performance.now();`);
    const askedAt = Date.now();
    await type('@', 100);
    const quick = state();
    const quickMs = Date.now() - askedAt;
    const asks = ev(`return performance.getEntriesByType('resource').filter(r => /registered-sessions/.test(r.name)).map(r => Math.round(r.duration)).slice(-6);`);   // how long the server took to answer each look of the page
    check(quick.open && quick.names.includes(DEMO) && !quick.names.includes('newcomer-lab'), 'an @ with an old list is answered at once with the names the page has (the reading takes 12 s)', `${quickMs} ms, ${quick.n} rows, the server's answers took ${asks.join(', ')} ms`);
    check(quickMs < 2500, 'and it took under 2.5 s from key to list, not 12', `${quickMs} ms (the server's answers took ${asks.join(', ')} ms)`);
    check(readingsBegun(lab) === before + 1, 'one new reading started behind it', `${readingsBegun(lab) - before}`);
    shot('after-02-old-list-at-once.png');
    const refreshed = await watch(24, (s) => s.names.includes('newcomer-lab'));
    process.stdout.write(`after, old list: ${story(refreshed)}\n`);
    const last = refreshed[refreshed.length - 1];
    const asked = ev(`return performance.getEntriesByType('resource').filter(r => /registered-sessions/.test(r.name) && r.startTime > ${markAt}).length;`);
    check(asked <= 16, 'the page asked the server a few times while the reading ran (about every 2 s), not in a loop', `${asked} requests since the @`);
    check(last.has.includes('newcomer-lab') && last.has.includes(DEMO), 'a name registered meanwhile appears when that reading ends, with no key pressed', `t=${last.t}s, ${last.n} rows`);
    check(readingsBegun(lab) === before + 1, 'still one reading', `${readingsBegun(lab) - before}`);
    shot('after-03-newcomer-appeared.png');
    process.stdout.write(`readings began at (s into the run): ${readingTimes(lab).map((t) => t - T0).join(', ')}\n`);
  } finally { /* finish stops the lab */ }
  finish(stop);
})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
