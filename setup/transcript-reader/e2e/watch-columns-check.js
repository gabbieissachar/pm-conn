#!/usr/bin/env node
'use strict';

// Three Watch columns at once, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr, a SCRATCH
// Claude config folder and Claude's permission asks ON, as the owner's reader has them (nothing real is touched: no pane, no ~/.claude, not port 8768).
// By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/watch-columns-check.js <scratch folder>
//
// What it guards: a browser keeps six connections open to one address and every wait of 25 seconds holds one. A lite page (a Watch column) that holds two
// waits (builds, and the permission asks) filled all six at three columns, so every other request of the columns queued until a wait ran out: opening a
// document (md-open), the 2-second state poll, a send, and with four columns the page load itself took up to 25 seconds, or never came. The check opens three columns
// (tabs with the lite page at ?conn=<n>&watch=1#s=<session>, 500 px wide like a column), lets them settle, and requires:
//   - three short requests made at once from the last column all come back in well under a second (the connections are there),
//   - the last column opens a document (Documents view, unfold, a file's row: its text comes from md-open) in well under two seconds,
//   - the last column loads another conversation (a fresh page load, as Conn does for a column that changes session) in under three seconds,
//   - a Claude permission ask reaches the column as a card within a few seconds and Allow once reaches the hook (the asks are short requests now),
//   - the column asked for the asks only with short requests: none of its `permissions` requests lasted more than a second.
// Before the lite page took the asks with short requests the first three failed (in the lab: the burst waited 16 to 18 s, a document 21 s, a column's load 23 s).

const fs = require('fs');
const path = require('path');
const { spawn, execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-watch-columns-lab'));
const { check, axi, ev, until, startLab, finish, sleep } = make('reader-watch-columns-check');

// An expression that waits inside the page: the tool prints its value like any other (a promise is awaited).
function evAsync(expression) {
  if (expression.length > 900) throw new Error(`the expression is ${expression.length} characters long: split it`);
  const line = axi('eval', expression).split('\n').find((l) => l.startsWith('result: '));
  if (!line) throw new Error('no result for: ' + expression);
  let value = JSON.parse(line.slice('result: '.length));
  while (typeof value === 'string') { try { value = JSON.parse(value); } catch (e) { break; } }
  return value;
}

(async () => {
  process.env.LAB_DOCS = '3';          // crew-1's latest reply names three markdown files (Documents view)
  process.env.LAB_FILLERS = '10';
  process.env.LAB_BIG_EXCHANGES = '60';
  const { lab, port, stop } = await startLab(folder, { CONN_READER_PERMISSIONS: '1' });
  const crew = lab.crew;
  const lite = (conn, n) => `http://localhost:${port}/setup/transcript-reader/out/live/index.html?conn=${conn}&watch=1#s=${crew[n - 1]}`;
  const world = () => JSON.parse(fs.readFileSync(lab.world, 'utf8'));
  const setStatus = (status) => { const w = world(); w.sessions[0].panes.find((p) => p.pane_id === 'w3:p1').agent_status = status; fs.writeFileSync(lab.world, JSON.stringify(w, null, 1)); };
  const drawn = `return { ok: document.querySelectorAll('#main .reply').length > 0 };`;

  // The scratch Claude config folder, set up with the hook's own installer; the command Claude Code would run is read back from the file it wrote.
  const config = path.join(folder, 'claude-config');
  fs.mkdirSync(config, { recursive: true });
  fs.writeFileSync(path.join(config, 'settings.json'), JSON.stringify({ model: 'x' }, null, 2));
  execFileSync('python3', ['-I', path.join(lab.repo, 'setup', 'transcript-reader', 'hooks', 'permission-hook.py'), 'install', '--config-dir', config, '--apply'], { encoding: 'utf8' });
  const commandLine = JSON.parse(fs.readFileSync(path.join(config, 'settings.json'), 'utf8')).hooks.PermissionRequest[0].hooks[0].command;
  const runClaudeHook = (payload) => {
    const child = spawn('sh', ['-c', commandLine], { env: { PATH: process.env.PATH, HOME: lab.home }, stdio: ['pipe', 'pipe', 'pipe'] });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    const done = new Promise((resolve) => child.on('close', (code) => resolve({ code, out })));
    child.stdin.end(JSON.stringify({ session_id: crew[0], cwd: '/lab/crew-1', permission_mode: 'default', hook_event_name: 'PermissionRequest', ...payload }));
    return { child, done };
  };

  try {
    // Three columns, one after another, each in its own tab: crew-2, crew-3, then crew-1 (the one with documents) last, which is measured.
    axi('open', 'about:blank');
    for (const n of [2, 3, 1]) {
      axi('newpage', lite(n, n));
      axi('emulate', '--viewport', '500x800x1');
      await until(drawn, `column ${n} drawn`, 30000);
    }
    check(true, 'three columns are open, the lite page at ?conn=<n>&watch=1 each');
    await sleep(4000);  // a page keeps its wait for builds one second after it loads: settle so every column holds what it will hold

    // The connections are there: three short requests at once come back at once.
    const burst = evAsync(`(async () => { const token = document.querySelector('meta[name=reader-token]').content; const t0 = performance.now();
      await Promise.all([1, 2, 3].map(() => fetch('/api/transcript-reader/state?boot=1', { headers: { 'x-transcript-reader-token': token }, cache: 'no-store' }).then((r) => r.json())));
      return Math.round(performance.now() - t0); })()`);
    check(burst < 500, 'three short requests made at once from the last column come back in well under a second', `${burst} ms`);
    await sleep(4000);  // a stalled request that finally ran frees its connection for a moment: settle again, so the next step meets the columns as they sit

    // A document opens: Documents view, unfold the folder, a markdown file's row; its text is read through md-open.
    const doc = evAsync(`(async () => { const t0 = performance.now(); document.getElementById('tab-doc').click();
      const unfold = [...document.querySelectorAll('button')].find((b) => /Unfold all/.test(b.textContent)); if (unfold) unfold.click();
      const row = [...document.querySelectorAll('.frow')].find((b) => /[.]md$/.test(b.title)); if (row) row.click();
      while (performance.now() - t0 < 40000 && !/Part 1 of notes/.test(document.getElementById('main').textContent)) await new Promise((r) => setTimeout(r, 5));
      return { ms: Math.round(performance.now() - t0), shown: /Part 1 of notes/.test(document.getElementById('main').textContent) }; })()`);
    check(doc.shown && doc.ms < 2000, 'a document opens in the last column in under two seconds', `${doc.ms} ms`);
    await sleep(4000);

    // The column moves to another conversation: the page loads again (a new ?conn=, as Conn does) and draws it.
    const started = Date.now();
    ev(`location.href = ${JSON.stringify(lite(77, 2))}; return true;`);
    await until(`return { ok: location.search.includes('conn=77') && document.querySelectorAll('#main .reply').length > 0 };`, 'the column on another conversation', 60000);
    const load = Date.now() - started;
    check(load < 3000, 'the column loads another conversation in under three seconds', `${load} ms`);
    await sleep(4000);

    // A permission ask for crew-1 (the column loads it again): it reaches the column within a few seconds, and Allow once reaches the hook.
    ev(`location.href = ${JSON.stringify(lite(78, 1))}; return true;`);
    await until(`return { ok: location.search.includes('conn=78') && document.querySelectorAll('#main .reply').length > 0 };`, 'the column on crew-1 again', 60000);
    await sleep(3000);
    setStatus('blocked');
    const asked = Date.now();
    const hook = runClaudeHook({ tool_name: 'Bash', tool_input: { command: 'make docs', description: 'Build the docs' } });
    await until(`return { ok: document.querySelectorAll('#main .ask-card.open').length === 1 };`, 'the ask card in the column', 20000);
    const shown = Date.now() - asked;
    check(shown < 6000, 'a permission ask shows as a card in the column within the state poll\'s two seconds and a short request', `${shown} ms`);
    ev(`document.querySelector('#main .ask-card.open .btn.allow').click(); return true;`);
    const out = await Promise.race([hook.done, sleep(15000).then(() => null)]);
    check(out && out.code === 0 && /"behavior":"allow"/.test(out.out.replace(/\s/g, '')), 'Allow once in the column reaches the hook', out ? out.out.slice(0, 120) : 'no answer');
    setStatus('idle');

    // The column took the asks with short requests only.
    const waits = ev(`return performance.getEntriesByType('resource').filter((e) => /transcript-reader\\/permissions[?]/.test(e.name)).map((e) => Math.round(e.responseEnd - e.startTime));`);
    check(waits.length >= 1 && Math.max(...waits) < 1000, 'every request the column made for the asks was short', JSON.stringify(waits));
    const events = ev(`return performance.getEntriesByType('resource').filter((e) => /transcript-reader\\/events[?]/.test(e.name)).length;`);
    check(events >= 1, 'and it still waits on the server for builds (one long wait is what a column keeps)', `${events} request(s) so far`);
  } catch (error) {
    check(false, 'the run finished', error.message);
  }
  finish(stop);
})();
