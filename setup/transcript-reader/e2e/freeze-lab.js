#!/usr/bin/env node
'use strict';

// Why a reader page stops updating while its conversation's log grows (the owner, 2026-11-25: leader-demo's transcript stopped at 10:58, in Conn, in a browser tab and on the phone, and Sync did
// nothing). A lab reader (pane_lab.py, its own port, a fake Herdr, never the owner's server) with pages open the way a person has them (the page's long poll on `events`, its state poll), a log
// that grows, and the rebuild worker (`reader.py worker`) killed, hung or slowed; the check watches what the server does about it. By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/freeze-lab.js <scenario> <scratch folder>
//
// Scenarios: baseline | killed-idle | hung-idle | hung-sync | slow (every start of the worker takes longer than the minute the server allows). Prints a timeline (seconds from the log write) and PASS/FAIL lines; the answer a scenario must give is in its first line.

const fs = require('fs');
const http = require('http');
const path = require('path');
const { execFileSync } = require('child_process');
const { make, sleep } = require('./axi');

const scenario = process.argv[2] || 'baseline';
const folder = path.resolve(process.argv[3] || path.join(require('os').tmpdir(), 'reader-freeze-lab'));
const { check, startLab } = make('reader-freeze-lab');
const API = '/api/transcript-reader/';
const TOKEN_HEADER = 'x-transcript-reader-token';

const t0 = Date.now();
const secs = () => ((Date.now() - t0) / 1000).toFixed(1).padStart(6);
const say = (text) => process.stdout.write(`${secs()}s  ${text}\n`);

function pids(lab, pattern) {
  const out = execFileSync('ps', ['-axo', 'pid=,command='], { encoding: 'utf8' });
  return out.split('\n').filter((l) => l.includes(lab.repo) && pattern.test(l)).map((l) => Number(l.trim().split(/\s+/)[0])).filter(Boolean);
}
const workerPids = (lab) => pids(lab, /reader\.py.* worker/);
const readerPids = (lab) => pids(lab, /reader\.py/);

(async () => {
  fs.mkdirSync(folder, { recursive: true });
  process.env.LAB_DOCS = '0';
  const { lab, page, port, outDir, stop } = await startLab(path.join(folder, scenario));
  const base = `http://localhost:${port}`;
  // A machine too busy to start the reader in a minute: a python3 first on the server's PATH that waits (the seconds in the `cold` file, when there is one) before it starts any reader.py, as a
  // cold start does on a loaded machine (the owner's load average was 36 on 25 November). Nothing else about the lab changes.
  const realPython = execFileSync('which', ['python3'], { encoding: 'utf8' }).trim();
  const coldFile = path.join(lab.bin, 'cold');
  fs.writeFileSync(coldFile, '0');   // a lab folder used before may hold the seconds of the last run
  fs.writeFileSync(path.join(lab.bin, 'python3'), `#!/bin/bash\nfor a in "$@"; do case "$a" in *reader.py) [ -f "${coldFile}" ] && sleep "$(cat "${coldFile}")"; break;; esac; done\nexec "${realPython}" "$@"\n`, { mode: 0o755 });
  const stampFile = path.join(outDir, 'prototype.stamp');
  const stamp = () => { try { return Number(fs.readFileSync(stampFile, 'utf8')); } catch { return 0; } };
  const logFile = path.join(lab.home, '.claude', 'projects', '-lab-crew-8', lab.crew[7] + '.jsonl');
  let n = 0;
  const grow = () => {
    n += 1;
    const now = new Date().toISOString();
    fs.appendFileSync(logFile, [
      { type: 'user', uuid: `u-freeze-${n}`, timestamp: now, cwd: '/lab/crew-8', message: { role: 'user', content: `Freeze question ${n}` } },
      { type: 'assistant', timestamp: now, cwd: '/lab/crew-8', message: { role: 'assistant', content: [{ type: 'text', text: `Freeze answer ${n} in crew-8.` }] } },
    ].map((r) => JSON.stringify(r) + '\n').join(''));
    return n;
  };
  const pageHas = (k) => { try { return fs.readFileSync(path.join(outDir, 'prototype.html'), 'utf8').includes(`Freeze answer ${k} in crew-8`); } catch { return false; } };
  const liteHas = (k) => { try { return fs.readFileSync(path.join(outDir, 'live', 's', lab.crew[7] + '.json'), 'utf8').includes(`Freeze answer ${k} in crew-8`); } catch { return false; } };

  // A page: the token its load was given, then the two calls it makes, as a browser tab makes them. Plain http, not fetch: Node's fetch sends Fetch-Metadata that marks it as a script,
  // which the page route refuses (it is for a tab).
  const request = (method, url, headers, body, ms) => new Promise((resolve) => {
    const req = http.request(url, { method, headers }, (res) => { let text = ''; res.on('data', (c) => { text += c; }); res.on('end', () => resolve({ status: res.statusCode, text })); });
    req.on('error', (e) => resolve({ status: 0, text: '', error: e.code || e.message }));
    req.setTimeout(ms, () => { req.destroy(); resolve({ status: 0, text: '', error: 'timeout' }); });
    if (body) req.write(body);
    req.end();
  });
  const token = ((await request('GET', page, {}, null, 20000)).text.match(/name="reader-token" content="([0-9a-f]{64})"/) || [])[1];
  if (!token) throw new Error('no token in the page');
  const call = async (method, p, body, ms = 120000) => {
    const res = await request(method, base + API + p, { [TOKEN_HEADER]: token, ...(method === 'POST' ? { origin: base } : {}), ...(body ? { 'content-type': 'application/json' } : {}) }, body ? JSON.stringify(body) : null, ms);
    let parsed = null;
    try { parsed = JSON.parse(res.text); } catch { parsed = null; }
    return { status: res.status, body: parsed, error: res.error };
  };
  // Three pages open: each is a long poll on events and a state poll every 2 s (what the page's own timers do while it is visible).
  let open = true;
  const pages = [];
  for (let i = 0; i < 3; i++) {
    pages.push((async () => { while (open) { await call('GET', `events?reader=${stamp()}&wait=25`, null, 40000); } })());
    pages.push((async () => { while (open) { await call('GET', 'state?follow=0', null, 40000); await sleep(2000); } })());
  }
  await sleep(1500);
  say(`pages open; stamp ${stamp()}, workers ${JSON.stringify(workerPids(lab))}`);

  // A first log write and its rebuild: what the lab does when nothing is wrong.
  const waitFor = async (what, ok, limitS) => { const end = Date.now() + limitS * 1000; while (Date.now() < end) { if (ok()) return true; await sleep(250); } return false; };
  let k = grow();
  say(`log written (${k})`);
  const first = await waitFor('the first rebuild', () => pageHas(k), 60);
  say(`the first rebuild ${first ? 'is in the page' : 'did not come'}; workers ${JSON.stringify(workerPids(lab))}`);
  check(first, 'a log write with pages open is rebuilt into the page (the lab with nothing wrong)');
  if (scenario === 'baseline') { open = false; await sleep(500); stop(); process.exit(first ? 0 : 1); }

  const wp = workerPids(lab)[0];
  if (scenario === 'killed-idle') {
    process.kill(wp, 'SIGKILL'); say(`worker ${wp} killed while idle`);
  } else if (scenario === 'slow') {
    fs.writeFileSync(coldFile, String(process.env.FREEZE_COLD_S || 75));
    process.kill(wp, 'SIGKILL'); say(`worker ${wp} killed; every start now takes ${fs.readFileSync(coldFile, 'utf8')} s before it reads a request`);
  } else if (scenario === 'hung-idle' || scenario === 'hung-sync') {
    process.kill(wp, 'SIGSTOP'); say(`worker ${wp} stopped (hung) while idle`);
  }
  k = grow();
  say(`log written (${k}) after the worker was disturbed`);
  let sync = null;
  if (scenario === 'hung-sync' || scenario === 'slow') { sync = call('POST', 'sync', {}, 200000).then((r) => { say(`sync answered ${r.status} ${JSON.stringify(r.body && (r.body.error || r.body.message || r.body.status))}`); return r; }); }
  // What the server says about its build and what runs, every few seconds, so the timeline shows when each thing happened.
  let lastLine = '';
  const watcher = (async () => {
    while (open) {
      const s = await call('GET', 'state?follow=0', null, 8000);
      const b = s.body && s.body.build;
      const line = `build ${JSON.stringify(b)} workers ${JSON.stringify(workerPids(lab))} readers ${JSON.stringify(readerPids(lab))} stamp ${stamp() > 0 ? Math.round(stamp()) : 0} page=${pageHas(k)} lite=${liteHas(k)}${s.status === 200 ? '' : ' state:' + s.status + (s.error || '')}`;
      if (line !== lastLine) { say(line); lastLine = line; }
      await sleep(1000);
    }
  })();
  const came = await waitFor('the rebuild', () => pageHas(k) && liteHas(k), Number(process.env.FREEZE_WAIT_S || 200));
  say(`the rebuild for write ${k} ${came ? 'came' : 'did NOT come'}; workers ${JSON.stringify(workerPids(lab))}, readers ${JSON.stringify(readerPids(lab))}`);
  check(came, `after the worker was ${scenario === 'killed-idle' ? 'killed' : 'hung'}, a write with pages open is rebuilt into the page`);
  if (sync) await sync;
  fs.writeFileSync(coldFile, '0');   // the machine is quiet again
  try { for (const p of workerPids(lab)) process.kill(p, 'SIGCONT'); } catch (e) { /* gone */ }
  open = false;
  await sleep(500);
  stop();
  process.exit(came ? 0 : 1);
})().catch((error) => { process.stderr.write(String(error && error.stack || error) + '\n'); process.exit(1); });
