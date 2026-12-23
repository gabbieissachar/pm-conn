#!/usr/bin/env node
'use strict';

// A page that stops updating while its conversation's log grows, in a real browser (chrome-devtools-axi, real clicks), against a lab copy of the reader on its own port with a fake Herdr (never
// a real pane, never the owner's server). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/reader-freeze-check.js <scratch folder> [screenshots folder]
//   FREEZE_LIMIT_S=150 (how long a page may stay behind), FREEZE_COLD_S=75 (how long every start of the rebuild worker takes)
//
// the owner, 2026-11-25: leader-demo's transcript stopped at 10:58 in Conn, in a browser tab and on the phone, and Sync did nothing; the machine's load average was 36. The lab makes that machine:
// every start of reader.py takes FREEZE_COLD_S seconds (longer than the minute the server used to give a rebuild) after the worker is killed, a reply is written to the log of the conversation on
// screen, and Sync is pressed. The page must show the reply within the limit.
//   1. the full page (out/prototype.html), with a click on its Sync button;
//   2. the lite page (out/live/index.html, what a Conn Watch column and the phone show), with no click: it only has to follow the log, as an open page does.
// On the server as it was, the first rebuild is stopped a minute in and the next one starts cold again, for ever; the page says "The rebuild took over a minute and was stopped." and stays behind.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-freeze-check-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const LIMIT_S = Number(process.env.FREEZE_LIMIT_S || 150);
const COLD_S = Number(process.env.FREEZE_COLD_S || 75);
const { axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-freeze-check');

const workerPids = (lab) => execFileSync('ps', ['-axo', 'pid=,command='], { encoding: 'utf8' }).split('\n')
  .filter((l) => l.includes(lab.repo) && /reader\.py.* worker/.test(l)).map((l) => Number(l.trim().split(/\s+/)[0])).filter(Boolean);

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  process.env.LAB_DOCS = '0';
  const { lab, page, port, stop } = await startLab(folder);
  const realPython = execFileSync('which', ['python3'], { encoding: 'utf8' }).trim();
  const coldFile = path.join(lab.bin, 'cold');
  fs.writeFileSync(coldFile, '0');
  // A python3 first on the server's PATH that waits the seconds in `cold` before it starts any reader.py: a cold start on a machine whose load average is 36.
  fs.writeFileSync(path.join(lab.bin, 'python3'), `#!/bin/bash\nfor a in "$@"; do case "$a" in *reader.py) sleep "$(cat "${coldFile}")"; break;; esac; done\nexec "${realPython}" "$@"\n`, { mode: 0o755 });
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
  const shows = (k) => ev(`return { ok: document.body.innerText.includes('Freeze answer ${k} in crew-8') };`);
  // Waits for the page to show the reply, up to the limit; the seconds it took, or null.
  async function showsWithin(k, label) {
    const started = Date.now();
    while (Date.now() - started < LIMIT_S * 1000) {
      try { if (shows(k).ok) return (Date.now() - started) / 1000; } catch (e) { /* the page is redrawing */ }
      await sleep(1000);
    }
    return null;
  }
  const behind = (what) => { try { return ev(`const b = document.getElementById('asof-text'); return { ok: true, text: b ? b.textContent : '', banner: [...document.querySelectorAll('.banner, .error, [role=alert]')].map((e) => e.textContent.trim().slice(0, 90)).join(' | ') };`); } catch (e) { return { text: String(e.message).slice(0, 80) }; } };
  const slowMachine = () => {
    fs.writeFileSync(coldFile, String(COLD_S));
    for (const pid of workerPids(lab)) { try { process.kill(pid, 'SIGKILL'); } catch (e) { /* gone */ } }
  };
  try {
    // ---- 1. the full page
    await openPage(page, '1000x900x1');
    pick('crew-8'); await sleep(1500);
    // The first reply, on a quiet machine, to know the lab works and to leave a warm worker to kill.
    grow();
    check(await showsWithin(1) !== null, 'the full page shows a reply written to the log (a quiet machine)');
    slowMachine();
    const k = grow();
    await sleep(2000);
    axi('screenshot', path.join(shots, 'full-1-behind.png'));
    ev(`document.getElementById('sync').click(); return true;`);   // Sync pressed, as Jordan did
    const full = await showsWithin(k);
    process.stdout.write(`      the full page after the worker was killed and every start takes ${COLD_S} s: ${full === null ? 'still behind after ' + LIMIT_S + ' s: ' + JSON.stringify(behind()) : 'shows the reply after ' + full.toFixed(0) + ' s'}\n`);
    axi('screenshot', path.join(shots, 'full-2-after.png'));
    check(full !== null, `the full page shows the reply within ${LIMIT_S} s although every start of the worker takes ${COLD_S} s and Sync was pressed`);

    // ---- 2. the lite page: what a Watch column and the phone show; no click, it follows the log
    fs.writeFileSync(coldFile, '0');
    const lite = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[7]}`;
    axi('open', 'about:blank'); axi('open', lite); await sleep(1500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    axi('open', 'about:blank'); axi('open', lite);
    await until(`return { ok: document.getElementById('main').children.length > 3 && document.body.innerText.includes('Freeze answer ${k} in crew-8') };`, 'the lite page with the last reply', 30000);
    grow();
    await sleep(500);
    slowMachine();
    const j = grow();
    await sleep(2000);
    axi('screenshot', path.join(shots, 'lite-1-behind.png'));
    const liteSeconds = await showsWithin(j);
    process.stdout.write(`      the lite page: ${liteSeconds === null ? 'still behind after ' + LIMIT_S + ' s' : 'shows the reply after ' + liteSeconds.toFixed(0) + ' s'}\n`);
    axi('screenshot', path.join(shots, 'lite-2-after.png'));
    check(liteSeconds !== null, `the lite page shows the reply within ${LIMIT_S} s although every start of the worker takes ${COLD_S} s`);
  } finally { fs.writeFileSync(coldFile, '0'); finish(stop); }
})().catch((error) => { process.stderr.write(String(error && error.stack || error) + '\n'); process.exit(1); });
