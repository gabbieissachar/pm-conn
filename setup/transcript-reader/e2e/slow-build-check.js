#!/usr/bin/env node
'use strict';

// The reader keeps updating when a rebuild takes longer than a minute, and its page says so while it waits (the owner's reader stood still for 87 minutes on
// 2026-11-25: the page kept the turns that were running at 18:39 as "No reply" and a row of tool steps, while the replies sat in the logs, under a first line that
// read "Synced hh:mm:ss"). In a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr (never a real pane, never the
// owner's server). By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/slow-build-check.js <new scratch folder> [--before <git rev>] [--no-worker-restart]
//
// The lab lists 192 conversations, as the owner's reading list is that big, and its python3 is a shim (slow_shim.py) in which every stat of a file costs SLOW_MS
// (7 ms), which is what a machine with a load of 17 to 30 on 10 cores did to a build: a build from nothing takes over two minutes here, a build after one new reply
// about a minute and a quarter. The page is open on crew-1, a tool step is written to its log with the machine quiet (the page shows "No reply" and the step), then
// the machine gets slow, the lab's rebuild worker is ended (the server replaces one after 500 builds or ten idle minutes, and the new one builds from nothing; the
// default, --no-worker-restart leaves it) and the reply is written. The check times, from the write, when the page shows the reply, what the server says about the
// build, and whether the first line of the page says it is catching up and names the build it shows. Then the same page, with the slowness taken away.
//
// --before <rev> runs the same world on the server and page of that revision (the files are put back as they were there): on b16b116 (the server that ended a
// rebuild a minute after it began) the reply never shows and the server says so each minute; on 5d75d83 (the worker beats and is judged by its silence) the reply
// shows and the first line still reads "Synced"; on this change it shows, and the line says it is catching up.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const http = require('http');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_FILLERS = process.env.LAB_FILLERS || '180';
process.env.LAB_BIG_EXCHANGES = process.env.LAB_BIG_EXCHANGES || '100';
const args = process.argv.slice(2);
const before = args.includes('--before') ? args[args.indexOf('--before') + 1] : null;
const folder = path.resolve(args.find((a) => !a.startsWith('--') && a !== before) || path.join(require('os').tmpdir(), 'reader-slow-build-lab'));
const { check, axi, ev, until, startLab, openPage, pick, finish, sleep } = make('reader-slow-build-check');
const SLOW_MS = process.env.SLOW_MS || '7';
const LIMIT_MS = Number(process.env.SLOW_LIMIT_MS || 300000);
const iso = (at) => new Date(at).toISOString();
const uuid = () => crypto.randomUUID();
const realPython = execFileSync('sh', ['-c', 'command -v python3'], { encoding: 'utf8' }).trim();

(async () => {
  const shim = `${folder}-shim`;
  fs.mkdirSync(shim, { recursive: true });
  fs.writeFileSync(path.join(shim, 'python3'), `#!/bin/sh\nexec "${realPython}" "${path.join(__dirname, 'slow_shim.py')}" "$@"\n`, { mode: 0o755 });
  const slow = path.join(folder, 'slow');
  fs.mkdirSync(slow, { recursive: true });
  fs.writeFileSync(path.join(slow, 'slow-ms'), '0');
  const started = await startLab(folder, {
    PATH: [shim, path.join(folder, 'bin'), process.env.PATH].join(path.delimiter), LAB_REAL_PYTHON: realPython, LAB_SLOW_DIR: slow,
  });
  const { lab, page, port, stop: stopLab } = started;
  let server = started.server;
  let stopServer = () => {};
  if (before) {
    // The revision's files go in, and the server is started again from them: node has read its own files (worker.js, api.js) by now, python and the page read theirs
    // each time they run.
    const root = execFileSync('git', ['-C', __dirname, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
    const code = path.join(lab.repo, 'setup', 'transcript-reader');
    for (const name of ['worker.js', 'api.js', 'reader.py', 'prototype/template.html']) {
      fs.writeFileSync(path.join(code, name), execFileSync('git', ['-C', root, 'show', `${before}:setup/transcript-reader/${name}`], { encoding: 'utf8', maxBuffer: 1 << 26 }));
    }
    server.kill();
    await sleep(1500);
    const env = { ...process.env, HOME: lab.home, PATH: [shim, path.join(folder, 'bin'), process.env.PATH].join(path.delimiter), LAB_REAL_PYTHON: realPython, LAB_SLOW_DIR: slow };
    server = require('child_process').spawn('node', [path.join(code, 'server.js'), '--port', String(port), '--root', lab.repo], { stdio: ['ignore', fs.openSync(path.join(folder, 'server.log'), 'a'), fs.openSync(path.join(folder, 'server.log'), 'a')], env });
    stopServer = () => { try { server.kill(); } catch (e) { /* gone */ } };
    for (let i = 0; i < 50; i += 1) { try { const r = await fetch(page); if (r.ok) break; } catch (e) { /* not up yet */ } await sleep(200); }
    process.stdout.write(`      server and page of ${before}\n`);
  }
  const stop = () => { stopServer(); stopLab(); };
  const home = path.join(lab.home);
  const lite = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`;
  const append = (records) => {
    const file = path.join(home, '.claude', 'projects', '-lab-crew-1', `${lab.crew[0]}.jsonl`);
    fs.appendFileSync(file, records.map((r) => JSON.stringify(r) + '\n').join(''));
  };
  const asked = (at, text) => ({ type: 'user', uuid: uuid(), timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'user', content: text } });
  const step = (at, id) => ({ type: 'assistant', uuid: uuid(), timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'assistant', content: [{ type: 'tool_use', id, name: 'Bash', input: { command: 'echo lab', description: 'Look' } }] } });
  const result = (at, id) => ({ type: 'user', uuid: uuid(), timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'lab' }] } });
  const said = (at, text) => ({ type: 'assistant', uuid: uuid(), timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'assistant', content: [{ type: 'text', text }] } });

  // Plain http, not fetch: Node's fetch sends Fetch-Metadata that marks it as a script, which the page route refuses (it is for a tab).
  const get = (url, headers = {}) => new Promise((resolve, reject) => http.get(url, { headers }, (res) => { let text = ''; res.on('data', (c) => { text += c; }); res.on('end', () => resolve(text)); }).on('error', reject));
  const serverBuild = async () => {
    const token = (await get(page)).match(/name="reader-token" content="([0-9a-f]{64})"/)[1];
    return JSON.parse(await get(`http://localhost:${port}/api/transcript-reader/state`, { 'x-transcript-reader-token': token })).build;
  };
  // The newest card of the conversation on screen: its words, the line of tool steps under it, and the page's own line about how current it is.
  const newest = () => ev(`const cards = [...document.querySelectorAll('#main .reply')]; const c = cards[cards.length - 1];
    const row = c && c.querySelector('.steps-row'); const at = document.getElementById('asof-text'), note = document.getElementById('follow-note');
    return { text: c ? c.innerText : '', steps: row ? row.textContent : '', sync: at ? at.textContent : '', note: note ? note.textContent : '', stale: Boolean(document.getElementById('asof') && document.getElementById('asof').classList.contains('stale')) };`);
  // The processes the lab's server started: the rebuild worker is the one whose command is reader.py worker.
  const workers = () => execFileSync('ps', ['-axo', 'pid=,ppid=,command='], { encoding: 'utf8' }).split('\n')
    .map((l) => l.trim().match(/^(\d+)\s+(\d+)\s+(.*)$/)).filter((m) => m && Number(m[2]) === server.pid && /reader\.py worker/.test(m[3])).map((m) => Number(m[1]));

  try {
    axi('open', 'about:blank'); axi('emulate', '--viewport', '1000x900x1');
    axi('open', lite); await sleep(1500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    axi('open', 'about:blank'); axi('open', lite);
    await until(`return { ok: document.getElementById('main').children.length > 1 };`, 'the lite page');
    await sleep(800);

    // 1. A quiet machine: a message and a tool step, no reply yet. The page shows them within seconds.
    const t1 = Date.now();
    append([asked(t1 - 3000, 'SLOWMARK-ASK: how is it going?'), step(t1 - 2000, 'toolu_slow_1'), result(t1 - 1900, 'toolu_slow_1')]);
    await until(`const cards = [...document.querySelectorAll('#main .reply')]; const c = cards[cards.length - 1]; return { ok: Boolean(c) && /1 step/.test(c.innerText) };`, 'the tool step on the page', 60000);
    const mid = newest();
    check(/^$|No reply|1 step/.test(mid.steps) && !/SLOWMARK-DONE/.test(mid.text), 'with the machine quiet the page shows the turn that is still running as it is: its tool step, no reply', JSON.stringify(mid.steps));
    axi('screenshot', path.join(folder, '1-running.png'));

    // 2. The machine gets slow, the worker is replaced (it builds from nothing) and the reply is written.
    fs.writeFileSync(path.join(slow, 'slow-ms'), SLOW_MS);
    if (!args.includes('--no-worker-restart')) for (const pid of workers()) { try { process.kill(pid, 'SIGKILL'); } catch (e) { /* gone */ } }
    await sleep(1200);   // the shim reads the delay twice a second
    const t0 = Date.now();
    append([said(t0, 'SLOWMARK-DONE: it went fine, nothing else to report.')]);
    const seen = [];
    let shownAt = null, behind = null;
    while (Date.now() - t0 < LIMIT_MS && shownAt === null) {
      await sleep(5000);
      let b = {}, p = {};
      try { b = await serverBuild(); } catch (e) { b = { read: e.message }; }
      try { p = newest(); } catch (e) { p = { text: '', sync: '', note: '' }; }
      const line = `${Math.round((Date.now() - t0) / 1000)} s: build ${JSON.stringify(b)}; page: ${JSON.stringify(p.sync)} ${p.note ? JSON.stringify(p.note) : ''}`;
      if (seen[seen.length - 1] !== line.replace(/^\d+ s: /, '')) { seen.push(line.replace(/^\d+ s: /, '')); process.stdout.write(`      ${line}\n`); }
      if (/SLOWMARK-DONE/.test(p.text)) shownAt = Date.now() - t0;
      else if (!behind && p.sync && !/^Synced/.test(p.sync)) { behind = { sync: p.sync, stale: p.stale }; axi('screenshot', path.join(folder, '2-behind.png')); }
    }
    process.stdout.write(`      the reply shows after ${shownAt === null ? 'never (limit ' + LIMIT_MS / 1000 + ' s)' : Math.round(shownAt / 1000) + ' s'}\n`);
    check(shownAt !== null, `the reply shows on the page although every rebuild takes over a minute (within ${LIMIT_MS / 1000} s)`, shownAt === null ? 'never' : `${Math.round(shownAt / 1000)} s`);
    check(behind !== null && /Showing the build of \d\d:\d\d:\d\d/.test(behind.sync), 'while the rebuild is slow the first line of the page says so and names the build it shows, not "Synced hh:mm:ss" alone', JSON.stringify(behind));
    axi('screenshot', path.join(folder, '3-after.png'));
    if (shownAt === null) {
      // The smallest counterfactual: the same log, the same page, the same code, and only the slowness taken away. The reply was in the log all along.
      fs.writeFileSync(path.join(slow, 'slow-ms'), '0');
      const t2 = Date.now();
      let recovered = null;
      while (Date.now() - t2 < 150000 && recovered === null) { await sleep(3000); try { if (/SLOWMARK-DONE/.test(newest().text)) recovered = Date.now() - t2; } catch (e) { /* drawing */ } }
      process.stdout.write(`      with the slowness taken away the page shows the reply after ${recovered === null ? 'never (limit 150 s)' : Math.round(recovered / 1000) + ' s'}\n`);
      check(recovered !== null, 'the same page shows the same reply once builds are quick again: the log and the page were right, and only the rebuild was being ended', recovered === null ? 'never' : `${Math.round(recovered / 1000)} s`);
    }

    // 3. The full page takes the same build.
    if (shownAt !== null) {
      fs.writeFileSync(path.join(slow, 'slow-ms'), '0');
      await openPage(page, '1000x900x1');
      pick('crew-1'); await sleep(900);
      const full = ev(`return { ok: document.getElementById('main').innerText.includes('SLOWMARK-DONE') };`);
      check(full.ok, 'the full page shows the reply too');
    }
  } catch (error) {
    check(false, 'the run finished', error.message);
  }
  finish(stop);
})();
