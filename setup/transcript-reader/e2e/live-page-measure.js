#!/usr/bin/env node
'use strict';

// What one conversation costs on the embedded page (prototype.html: every listed conversation in one 86 MB page, the Reader view's page today) and on the live page
// (live/index.html: the same code, one conversation object loaded). The first measurement of the Reader view on the live page (ROADMAP "S4a"), to be run before anything is
// switched on, and again whenever the pages change. A lab copy of the reader on its own port with a fake Herdr (never a real pane, never the owner's server or data):
// invented conversations of several sizes, a reading list the size of the owner's (the embedded page is about 86 MB there), the same conversation opened on each page, and
//   - a real WKWebView (wk-memory.swift, the engine of Conn's Reader view): the web process's physical footprint, the number Activity Monitor shows, and
//   - a real browser (chrome-devtools-axi, headless Chrome): the JavaScript heap, the elements, the turns drawn and the bytes the page took over the wire.
// By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/live-page-measure.js <new scratch folder> [--settle 40] [--no-wk] [--no-chrome] [--scale 1] [--draw-wait 900]
//
// --scale multiplies the exchanges of every conversation (0.5 for a lighter lab; 2 makes the lab's embedded page about the owner's 86 MB, its biggest conversation about 15 MB). --draw-wait is how many seconds Chrome is given to draw a page. Prints a table and writes <folder>/results.json. The footprint of a web process moves with
// WebKit's garbage collector, so each run waits --settle seconds after the page is drawn and reports the median of its last three samples (taken 5 s apart).

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFileSync, spawn } = require('child_process');
const { make } = require('./axi');

const args = process.argv.slice(2);
const VALUE_FLAGS = ['--settle', '--scale', '--draw-wait'];
const flag = (name, fallback) => (args.includes(name) ? args[args.indexOf(name) + 1] : fallback);
const settle = Number(flag('--settle', 40));
const scale = Number(flag('--scale', 1));
const noWk = args.includes('--no-wk'), noChrome = args.includes('--no-chrome');
if (args.includes('--tour') || args.includes('--tour-only')) throw new Error('the tour of conversations moved to reader-tour.js: it goes through Conn\'s own web view, with conversations whose ids differ in their first eight characters');
const folder = path.resolve(args.find((a, i) => !a.startsWith('--') && !VALUE_FLAGS.includes(args[i - 1])) || path.join(require('os').tmpdir(), 'reader-live-measure'));
process.env.LAB_FILLERS = process.env.LAB_FILLERS || '70';
const { check, axi, ev, startLab, finish, sleep } = make('reader-live-page-measure');
const iso = (at) => new Date(at).toISOString();
const uuid = () => crypto.randomUUID();
const median = (xs) => { const s = [...xs].sort((a, b) => a - b); return s.length ? s[Math.floor(s.length / 2)] : 0; };

// One exchange of a working leader's conversation: the question, some tool steps with their output, and a reply of a few paragraphs (about 6 KB once built, as the owner's are).
const para = (n, k) => `Paragraph ${n} of the reply: the retry job follows the refund rule, and the webhook handler checks the signature before it writes. ${'More words of the same kind to give the reply a realistic weight. '.repeat(k)}`;
function exchange(at, n, cwd) {
  const out = [{ type: 'user', uuid: uuid(), timestamp: iso(at), cwd, message: { role: 'user', content: `Question ${n}: please check the retry job and say what changes. ${'Context of the question. '.repeat(10)}` } }];
  for (let k = 0; k < 5; k += 1) {
    const id = `t${n}-${k}`;
    out.push({ type: 'assistant', timestamp: iso(at + 1000 + k * 500), cwd, message: { role: 'assistant', content: [{ type: 'text', text: `Working note ${k} of turn ${n}.` }, { type: 'tool_use', id, name: 'Bash', input: { command: `grep -rn "retry" src/ | head -${k + 3}` } }] } });
    out.push({ type: 'user', timestamp: iso(at + 1200 + k * 500), cwd, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'src/retry.js:12: const retry = 3;\n'.repeat(12) }] } });
  }
  out.push({ type: 'assistant', timestamp: iso(at + 9000), cwd, message: { role: 'assistant', content: [{ type: 'text', text: [para(n, 6), para(n + 1, 6), '- one\n- two\n- three', para(n + 2, 4)].join('\n\n') }] } });
  return out;
}
function writeLog(file, total, cwd) {
  const t0 = Date.now() - 3 * 86400000 - total * 40000;
  let records = [];
  for (let n = 0; n < total; n += 1) records = records.concat(exchange(t0 + n * 40000, n, cwd));
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, records.map((r) => JSON.stringify(r) + '\n').join(''));
}

// The conversations measured, by name: an exchange count and which conversation of the lab holds it. The other crew conversations and the fillers give the reading list its size.
const MEASURED = [
  { name: 'tiny', exchanges: 12, crew: 7 },
  { name: 'small', exchanges: 200, crew: 4 },
  { name: 'medium', exchanges: 1000, crew: 2 },
  { name: 'large', exchanges: 2400, crew: 0 },
];
const OTHER_CREW = { 1: 1700, 3: 1300, 5: 500, 6: 60 };
const FILLER_EXCHANGES = 90;

(async () => {
  const started = await startLab(folder, {});
  const { lab, port, stop, outDir } = started;
  const env = { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH };
  const logOf = (n) => path.join(lab.home, '.claude', 'projects', `-lab-crew-${n + 1}`, `${lab.crew[n]}.jsonl`);
  for (const m of MEASURED) writeLog(logOf(m.crew), Math.round(m.exchanges * scale), `/lab/crew-${m.crew + 1}`);
  for (const [n, total] of Object.entries(OTHER_CREW)) writeLog(logOf(Number(n)), Math.round(total * scale), `/lab/crew-${Number(n) + 1}`);
  for (let n = 0; n < Number(process.env.LAB_FILLERS); n += 1) {
    const sid = `f111e700-${String(n).padStart(4, '0')}-4000-8000-${String(n).padStart(12, '0')}`;
    writeLog(path.join(lab.home, '.claude', 'projects', `-lab-filler-${n}`, `${sid}.jsonl`), Math.max(2, Math.round(FILLER_EXCHANGES * scale)), `/lab/filler-${n}`);
  }
  const t0 = Date.now();
  execFileSync('python3', ['-I', path.join(lab.repo, 'setup', 'transcript-reader', 'reader.py'), 'rebuild'], { env, cwd: lab.repo, timeout: 1800000, stdio: 'ignore' });
  const built = Math.round((Date.now() - t0) / 1000);
  const size = (file) => { try { return fs.statSync(file).size; } catch (e) { return 0; } };
  const pageBytes = size(path.join(outDir, 'prototype.html'));
  process.stdout.write(`      lab: ${(pageBytes / 1e6).toFixed(1)} MB embedded page, built in ${built} s, ${fs.readdirSync(path.join(outDir, 'live', 's')).length} conversation objects\n`);
  const rows = MEASURED.map((m) => ({ ...m, id: lab.crew[m.crew], object: size(path.join(outDir, 'live', 's', `${lab.crew[m.crew]}.json`)) }));
  for (const r of rows) process.stdout.write(`      ${r.name}: ${Math.round(r.exchanges * scale)} exchanges, object ${(r.object / 1e6).toFixed(2)} MB\n`);
  check(pageBytes > 0 && rows.every((r) => r.object > 0), 'the lab built both pages');
  const embedded = (id) => `http://localhost:${port}/setup/transcript-reader/out/prototype.html#s=${id}`;
  const live = (id) => `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${id}`;
  const results = { lab: { embeddedPageBytes: pageBytes, scale, settleSeconds: settle, loadAverage: require('os').loadavg()[0] }, rows: [] };

  // ---- a real WKWebView: the footprint of the web process
  if (!noWk) {
    const binary = path.join(folder, 'wk-memory');
    execFileSync('swiftc', ['-O', '-o', binary, path.join(__dirname, 'wk-memory.swift')], { stdio: 'inherit', timeout: 600000 });
    const footprint = (url) => new Promise((resolve) => {
      let out = '';
      const child = spawn(binary, [url, String(settle), '5', '1000', '900'], { stdio: ['ignore', 'pipe', 'inherit'] });
      child.stdout.on('data', (d) => { out += d; });
      child.on('exit', () => {
        const samples = out.split('\n').filter((l) => l.startsWith('SAMPLE ')).map((l) => l.split(' ').slice(1).map(Number));
        resolve({ ready: /^READY/m.test(out), mb: median(samples.slice(-3).map((s) => s[1])), peak: Math.max(0, ...samples.map((s) => s[1])), elements: samples.length ? samples[samples.length - 1][2] : 0 });
      });
    });
    for (const r of rows) {
      const a = await footprint(embedded(r.id)), b = await footprint(live(r.id));
      r.wk = { embedded: a, live: b };
      process.stdout.write(`      WKWebView ${r.name.padEnd(6)} embedded ${String(a.mb).padStart(5)} MB (peak ${a.peak}, ${a.elements} elements)   live ${String(b.mb).padStart(5)} MB (peak ${b.peak}, ${b.elements} elements)${a.ready && b.ready ? '' : '   NOT READY'}\n`);
    }
    check(rows.every((r) => r.wk.embedded.ready && r.wk.live.ready && r.wk.embedded.mb > 0 && r.wk.live.mb > 0), 'WKWebView: both pages drew every conversation and the footprint was read');
  }

  // ---- a real browser: the JavaScript heap, the drawn turns and the bytes over the wire
  if (!noChrome) {
    const open = (url) => { try { axi('open', url); } catch (e) { /* a big page takes the tool longer than its 10 s: it is loading all the same */ } };
    const drawn = async () => { for (let i = 0; i < Number(flag('--draw-wait', 900)); i += 1) { await sleep(1000); try { if (ev(`return / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0;`)) return true; } catch (e) { /* loading */ } } return false; };
    const read = () => ev(`const m = performance.memory || {}; const n = performance.getEntriesByType('navigation')[0] || {}; return { heap: Math.round((m.usedJSHeapSize || 0) / 1048576), nodes: document.getElementsByTagName('*').length, turns: document.querySelectorAll('[id^="ex-"]').length, drawnMs: Math.round(n.domContentLoadedEventEnd || 0) };`);
    const wire = () => ev(`const n = performance.getEntriesByType('navigation')[0] || {}; const r = performance.getEntriesByType('resource').filter(e => /\\/(out\\/live|api\\/transcript-reader\\/(delta|page))/.test(e.name)); return { page: Math.round((n.decodedBodySize || 0) / 1024), objects: Math.round(r.reduce((a, e) => a + (e.decodedBodySize || 0), 0) / 1024) };`);
    axi('open', 'about:blank'); axi('emulate', '--viewport', '1000x900x1');
    // The embedded page follows the pane Herdr has in focus unless told not to (the lite page does not): off, on this origin, before either page is opened on a conversation.
    open(live(rows[0].id)); await drawn();
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    for (const r of rows) {
      r.chrome = {};
      for (const [kind, url] of [['embedded', embedded(r.id)], ['live', live(r.id)]]) {
        open('about:blank');
        open(url);
        const ok = await drawn();
        await sleep(settle * 250);
        let sample = null, bytes = null;
        try { sample = read(); bytes = wire(); } catch (e) { /* reported below */ }
        r.chrome[kind] = { ok, ...sample, wireKB: bytes };
      }
      const a = r.chrome.embedded, b = r.chrome.live;
      process.stdout.write(`      Chrome    ${r.name.padEnd(6)} embedded heap ${a.heap} MB (${a.nodes} elements, ${a.turns} turns, ${a.wireKB ? Math.round(a.wireKB.page / 1024) : '?'} MB page)   live heap ${b.heap} MB (${b.nodes} elements, ${b.turns} turns, ${b.wireKB ? ((b.wireKB.page + b.wireKB.objects) / 1024).toFixed(1) : '?'} MB loaded)\n`);
    }
    axi('open', 'about:blank');
    check(rows.every((r) => r.chrome.embedded.ok && r.chrome.live.ok), 'Chrome: both pages drew every conversation');
    // The same conversation, the same turns drawn on both pages: what the reader sees does not change.
    check(rows.every((r) => r.chrome.embedded.turns === r.chrome.live.turns), 'Chrome: the live page draws as many turns of the conversation as the embedded page', rows.map((r) => `${r.name} ${r.chrome.embedded.turns}/${r.chrome.live.turns}`).join(', '));
  }
  results.rows = rows;
  fs.writeFileSync(path.join(folder, 'results.json'), JSON.stringify(results, null, 1));
  finish(stop);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
