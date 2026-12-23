#!/usr/bin/env node
'use strict';

// A reader page left open on a conversation that is working does not grow without end (the owner, 2026-11-26: a web process
// of Conn, on the reader's address, was at 8.5 GB 23 minutes after it started). The lite page of a Watch column held every version of the conversation it showed: the loader kept one
// entry per (object, stamp) and a conversation that is working gets a new stamp with every build, so a 14 MB conversation left a new 60 to 100 MB copy behind every few seconds.
//
// A lab copy of the reader on its own port with a fake Herdr (never a real pane, never the owner's server), a conversation of the owner's biggest size (2,200 exchanges, about 14 MB
// built) and one new turn written to its log every EVERY seconds, as a working leader does. The lite page of a Watch column (`?watch=1`) is open on it, in
//   - a real browser (chrome-devtools-axi): the JavaScript heap and the elements, each sample, and
//   - a real WKWebView (wk-memory.swift, the engine of Conn's columns): the web process's physical footprint, the number Activity Monitor shows,
// and the check asks that neither the heap nor the footprint grows by more than a share of one copy of the conversation per build. By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/memory-check.js <new scratch folder> [--before <git rev>] [--page lite|full] [--minutes 5] [--every 10] [--no-wk] [--no-chrome]
//
// --before <rev> puts that revision's prototype/hosted.js into the lab (the page code it had), so the growth can be seen on the page as it was: on 4bf07e4 and every revision up to the
// change that fixed this (a revision before c95b382), the heap and the footprint grow with every build, about a copy of the conversation each.
// --page full opens the Reader column's page (prototype.html, which takes its turns through live.delta and mergeDelta, not through the lite page's loader) instead of the Watch column's.
//
// The footprint of a web process moves up and down with WebKit's garbage collector, so neither it nor the heap is judged by its last sample: each is a line through the samples
// after a two minute warm-up (MB per minute), and the mean of the last third of the run against the mean of the first third. A run of 15 minutes (--minutes 15) is what to
// quote; a run of 5 is a quick look.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile, execFileSync, spawn } = require('child_process');
const { make } = require('./axi');

const args = process.argv.slice(2);
const VALUE_FLAGS = ['--before', '--minutes', '--every', '--page'];
const flag = (name, fallback) => (args.includes(name) ? args[args.indexOf(name) + 1] : fallback);
const before = flag('--before', null);
const minutes = Number(flag('--minutes', 5));
const every = Number(flag('--every', 10));
const pageKind = flag('--page', 'lite');
if (!['lite', 'full'].includes(pageKind)) throw new Error('--page is lite or full');
const noWk = args.includes('--no-wk'), noChrome = args.includes('--no-chrome');
const folder = path.resolve(args.find((a, i) => !a.startsWith('--') && !VALUE_FLAGS.includes(args[i - 1])) || path.join(require('os').tmpdir(), 'reader-memory-lab'));
process.env.LAB_FILLERS = process.env.LAB_FILLERS || '60';
const { check, axi, ev, startLab, finish, sleep } = make('reader-memory-check');
const iso = (at) => new Date(at).toISOString();
const uuid = () => crypto.randomUUID();
// A line through [x, y] points by least squares: y per x.
const slope = (points) => {
  const n = points.length;
  if (n < 2) return 0;
  const mx = points.reduce((a, p) => a + p[0], 0) / n, my = points.reduce((a, p) => a + p[1], 0) / n;
  const den = points.reduce((a, p) => a + (p[0] - mx) ** 2, 0);
  return den ? points.reduce((a, p) => a + (p[0] - mx) * (p[1] - my), 0) / den : 0;
};
const mean = (xs) => (xs.length ? xs.reduce((a, b) => a + b, 0) / xs.length : 0);
// What a series of { t seconds, v MB } did over the run, past the warm-up: MB per minute by a line through the samples, and the last third's mean less the first third's.
function trend(series, warm = 120) {
  const rest = series.filter((s) => s.t >= warm);
  const third = Math.max(1, Math.floor(rest.length / 3));
  return { perMinute: slope(rest.map((s) => [s.t / 60, s.v])), thirds: mean(rest.slice(-third).map((s) => s.v)) - mean(rest.slice(0, third).map((s) => s.v)), n: rest.length };
}
// The thresholds. A copy of the lab's conversation held per build is 30 to 60 MB of heap and 100 MB and more of footprint, a build every `every` seconds, so a loader that keeps
// them climbs by hundreds of MB a minute; a page that holds one copy sits within the garbage collector's swing.
const LIMIT = { heapPerMinute: 4, heapThirds: 25, footprintPerMinute: 15, footprintThirds: 120 };

// One exchange of a working leader's conversation: the question, some tool steps with their output, and a reply of a few paragraphs (about 6 KB once built, as the owner's are).
const para = (n, k) => `Paragraph ${n} of the reply: the retry job follows the refund rule, and the webhook handler checks the signature before it writes. ${'More words of the same kind to give the reply a realistic weight. '.repeat(k)}`;
function exchange(at, n, cwd) {
  const out = [{ type: 'user', uuid: uuid(), timestamp: iso(at), cwd, message: { role: 'user', content: `Question ${n}: please check the retry job and say what changes. ${'Context of the question. '.repeat(10)}` } }];
  for (let k = 0; k < 5; k += 1) {
    const id = `t${n}-${k}`;
    out.push({ type: 'assistant', timestamp: iso(at + 1000 + k * 500), cwd, message: { role: 'assistant', content: [{ type: 'text', text: `Working note ${k} of turn ${n}.` }, { type: 'tool_use', id, name: 'Bash', input: { command: `grep -rn "retry" src/ | head -20 # step ${k}`, description: `Look at the retry code, step ${k}` } }] } });
    out.push({ type: 'user', timestamp: iso(at + 1200 + k * 500), cwd, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'src/retry.js:12: const retry = 3;\n'.repeat(12) }] } });
  }
  out.push({ type: 'assistant', timestamp: iso(at + 9000), cwd, message: { role: 'assistant', content: [{ type: 'text', text: [para(n, 6), para(n + 1, 6), '- one\n- two\n- three', para(n + 2, 4)].join('\n\n') }] } });
  return out;
}

(async () => {
  const started = await startLab(folder, {});
  const { lab, port, stop, outDir } = started;
  const sid = lab.crew[0];
  const logFile = path.join(lab.home, '.claude', 'projects', '-lab-crew-1', `${sid}.jsonl`);
  if (before) {
    const root = execFileSync('git', ['-C', __dirname, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
    const code = path.join(lab.repo, 'setup', 'transcript-reader');
    fs.writeFileSync(path.join(code, 'prototype', 'hosted.js'), execFileSync('git', ['-C', root, 'show', `${before}:setup/transcript-reader/prototype/hosted.js`], { encoding: 'utf8', maxBuffer: 1 << 26 }));
    process.stdout.write(`      page loader of ${before}\n`);
  }
  const total = Number(process.env.EXCHANGES || 2200);
  const t0 = Date.now() - total * 40000;
  let records = [];
  for (let n = 0; n < total; n += 1) records = records.concat(exchange(t0 + n * 40000, n, '/lab/crew-1'));
  fs.writeFileSync(logFile, records.map((r) => JSON.stringify(r) + '\n').join(''));
  let turn = total;
  const write = () => { fs.appendFileSync(logFile, exchange(Date.now(), turn, '/lab/crew-1').map((r) => JSON.stringify(r) + '\n').join('')); turn += 1; };
  // The lab's server rebuilds when asked (the page's own poll does, once a page is open; this asks for the first one, as the Sync button does), and then has the big conversation.
  const base = `http://localhost:${port}`;
  // curl, not fetch: Node's fetch sends `sec-fetch-mode: cors`, for which the server does not fill the page's token in (a browser's navigation and curl get it).
  const curl = (argv) => new Promise((resolve) => execFile('curl', ['-s', '--max-time', '120', ...argv], { maxBuffer: 1 << 28 }, (e, out) => resolve(e ? '' : String(out))));
  let token;
  for (let i = 0; i < 60 && !token; i += 1) {
    token = ((await curl([`${base}/setup/transcript-reader/out/live/index.html`])).match(/name="reader-token" content="([^"]*)"/) || [])[1];
    if (!token) await sleep(2000);
  }
  const sync = () => curl(['-X', 'POST', '-H', `x-transcript-reader-token: ${token}`, '-H', 'content-type: application/json', '-H', `origin: ${base}`, '-d', '{}', `${base}/api/transcript-reader/sync`]);
  const objects = path.join(outDir, 'live', 's');
  let size = 0;
  for (let i = 0; i < 300 && size < 5e6; i += 1) {
    await sync();
    try { const names = fs.readdirSync(objects).filter((x) => x.startsWith(sid.slice(0, 8))); size = names.length ? fs.statSync(path.join(objects, names[0])).size : 0; } catch (e) { size = 0; }
    if (size < 5e6) await sleep(3000);
  }
  process.stdout.write(`      conversation of ${total} exchanges: ${(fs.statSync(logFile).size / 1e6).toFixed(1)} MB of log, ${(size / 1e6).toFixed(1)} MB built; page: ${pageKind}; one turn every ${every} s for ${minutes} min\n`);
  check(size > 5e6, 'the lab has a conversation of the owner\'s size', `${(size / 1e6).toFixed(1)} MB`);
  const lite = pageKind === 'full' ? `http://localhost:${port}/setup/transcript-reader/out/prototype.html#s=${sid}` : `http://localhost:${port}/setup/transcript-reader/out/live/index.html?conn=1&watch=1#s=${sid}`;
  const builds = (dir) => { try { return JSON.parse(fs.readFileSync(path.join(dir, 'live', 'index.json'), 'utf8')).as_of; } catch (e) { return 0; } };

  // ---- a real browser
  if (!noChrome) {
    // A page of 2,200 turns can take the browser tool longer than its 10 s for the accessibility tree that `open` waits for on a busy machine: the page is loading all the same.
    const open = (url) => { try { axi('open', url); } catch (e) { /* loading */ } };
    const drawn = async () => { for (let i = 0; i < 240; i += 1) { await sleep(1000); try { if (ev(`return / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0;`)) return true; } catch (e) { /* loading */ } } return false; };
    axi('open', 'about:blank'); axi('emulate', '--viewport', '700x900x1');
    open(lite); await drawn();
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    open('about:blank'); open(lite);
    check(await drawn(), `Chrome: the ${pageKind === 'full' ? 'Reader column\'s page' : 'lite page of a Watch column'} is drawn on the big conversation`);
    const read = () => ev(`const m = performance.memory || {}; return { used: Math.round((m.usedJSHeapSize || 0) / 1048576), nodes: document.getElementsByTagName('*').length, turns: document.querySelectorAll('[id^="ex-"]').length };`);
    const samples = [];
    const begin = Date.now();
    let last = 0, next = 0;
    const startBuild = builds(outDir);
    process.stdout.write('      Chrome: seconds, JS heap MB, elements, turns drawn\n');
    while (Date.now() - begin < minutes * 60000) {
      if (Date.now() - last >= every * 1000) { write(); last = Date.now(); }
      if (Date.now() - next >= 20000) {
        next = Date.now();
        let r; try { r = read(); } catch (e) { r = null; }
        if (r) { samples.push({ t: Math.round((Date.now() - begin) / 1000), ...r }); process.stdout.write(`      ${String(samples[samples.length - 1].t).padStart(5)}  ${String(r.used).padStart(6)}  ${String(r.nodes).padStart(7)}  ${r.turns}\n`); }
      }
      await sleep(1000);
    }
    const first = samples[1] || samples[0], end = samples[samples.length - 1];
    check(samples.length >= 4 && end.turns - first.turns >= 4, 'Chrome: the page took the new turns all the time (it was showing the conversation as it changed)', `${first.turns} turns drawn at ${first.t} s, ${end.turns} at ${end.t} s`);
    const heap = trend(samples.map((s) => ({ t: s.t, v: s.used })), Math.min(120, minutes * 60 / 3));
    const peak = Math.max(...samples.slice(1).map((s) => s.used));
    process.stdout.write(`      Chrome: JS heap ${heap.perMinute.toFixed(1)} MB/min by a line through ${heap.n} samples, last third ${heap.thirds >= 0 ? '+' : ''}${heap.thirds.toFixed(0)} MB on the first, peak ${peak} MB\n`);
    check(heap.perMinute < LIMIT.heapPerMinute && heap.thirds < LIMIT.heapThirds, 'Chrome: the JavaScript heap did not grow by a copy of the conversation per build', `${first.used} MB at ${first.t} s, ${end.used} MB at ${end.t} s, ${heap.perMinute.toFixed(1)} MB/min (limit ${LIMIT.heapPerMinute}), last third ${heap.thirds.toFixed(0)} MB over the first (limit ${LIMIT.heapThirds})`);
    axi('open', 'about:blank');
  }

  // ---- a real WKWebView
  if (!noWk) {
    const binary = path.join(folder, 'wk-memory');
    execFileSync('swiftc', ['-O', '-o', binary, path.join(__dirname, 'wk-memory.swift')], { stdio: 'inherit', timeout: 600000 });
    let out = '';
    const child = spawn(binary, [lite, String(minutes * 60), '20', '700', '900'], { stdio: ['ignore', 'pipe', 'inherit'] });
    child.stdout.on('data', (d) => { out += d; process.stdout.write(String(d).split('\n').filter(Boolean).map((l) => `      WKWebView ${l}\n`).join('')); });
    const done = new Promise((resolve) => child.on('exit', resolve));
    let last = 0;
    const begin = Date.now();
    while (child.exitCode === null && Date.now() - begin < (minutes * 60 + 600) * 1000) {
      if (/READY/.test(out) && Date.now() - last >= every * 1000) { write(); last = Date.now(); }
      await sleep(1000);
    }
    await done;
    const samples = out.split('\n').filter((l) => l.startsWith('SAMPLE ')).map((l) => l.split(' ').slice(1).map(Number)).map(([t, mb, nodes]) => ({ t, mb, nodes }));
    check(samples.length >= 4 && samples.every((s) => s.mb > 0), 'WKWebView: the web process\'s footprint was read all along', `${samples.length} samples`);
    if (samples.length >= 4) {
      const first = samples[1], end = samples[samples.length - 1];
      check(end.nodes > first.nodes, 'WKWebView: the page took the new turns all the time', `${first.nodes} elements at ${first.t} s, ${end.nodes} at ${end.t} s`);
      const foot = trend(samples.map((s) => ({ t: s.t, v: s.mb })), Math.min(120, minutes * 60 / 3));
      process.stdout.write(`      WKWebView: footprint ${foot.perMinute.toFixed(1)} MB/min by a line through ${foot.n} samples, last third ${foot.thirds >= 0 ? '+' : ''}${foot.thirds.toFixed(0)} MB on the first\n`);
      check(foot.perMinute < LIMIT.footprintPerMinute && foot.thirds < LIMIT.footprintThirds, 'WKWebView: the footprint did not grow by a copy of the conversation per build', `${first.mb} MB at ${first.t} s, ${end.mb} MB at ${end.t} s, ${foot.perMinute.toFixed(1)} MB/min (limit ${LIMIT.footprintPerMinute}), last third ${foot.thirds.toFixed(0)} MB over the first (limit ${LIMIT.footprintThirds})`);
    }
  }
  finish(stop);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
