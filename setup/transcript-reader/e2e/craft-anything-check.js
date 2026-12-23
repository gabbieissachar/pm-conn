#!/usr/bin/env node
'use strict';

// A Craft Anything build in the reader, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr and a scratch HOME
// (nothing real is touched: no pane, no ~/.claude, no real project folder, not port 8768). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/craft-anything-check.js <scratch folder>
//
// The lab gets a Craft Anything project folder of made-up files (craft.json, build-activity.log) and a made-up Claude Code log of the builder's session, in no Herdr pane, and
// the check requires, end to end through the lab's own reader.py, server and worker:
//   - the lab reader lists the builder session by itself (sessions.txt), once, and a session a person closed is not listed again;
//   - the lite page names it "Craft Anything · simple-gardenplan" in its session picker and heads it "Craft Anything build · ...", not "No Herdr pane found";
//   - the glance feed gives it the title Conn's starred chip, Cmd+K and Watch column show;
//   - each turn carries the app's own lines in one row under its message (the count and the newest line), opened to every line, with the right marks;
//   - a line the app writes after the builder's log went quiet (its last check) reaches the open page by itself, through the server's watch of the project's files;
//   - the page has no sideways scroll at 360 px, and the row reads in the dark scheme too.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-craft-anything-lab'));
const shots = process.argv[3] ? path.resolve(process.argv[3]) : null;  // a folder for pictures of the page, when asked for
const { check, axi, ev, until, startLab, finish, sleep } = make('reader-craft-anything-check');

const Q = 'd1a2b3c4-4444-4444-8444-444444444444';
const iso = (seconds) => new Date(seconds * 1000).toISOString();
const clock = (seconds) => new Date(seconds * 1000).toISOString().slice(11, 19);
const jsonl = (records) => records.map((record) => JSON.stringify(record)).join('\n') + '\n';

function writeProject(home, now) {
  const project = path.join(home, 'craft-lab', 'simple-gardenplan');
  fs.mkdirSync(project, { recursive: true });
  const t0 = Math.floor(now - 1800);  // the build began half an hour ago
  fs.writeFileSync(path.join(project, 'craft.json'), JSON.stringify({
    version: 5, name: 'simple-gardenplan', status: 'ready', agent_session: Q, agent_session_by: 'claude-code', app_in_root: true, updated_ms: (now - 60) * 1000,
    checks: [{ round: 1, check: 'build', passed: true, note: 'built', at_ms: (t0 + 700) * 1000 }, { round: 1, check: 'own-tests', passed: false, note: '2 of 9 failed', at_ms: (t0 + 701) * 1000 }],
  }));
  const day = new Date(t0 * 1000).toISOString().slice(0, 10);
  fs.writeFileSync(path.join(project, 'build-activity.log'), [
    `--- Craft Anything 0.6.1: a run started ${day} ${clock(t0 - 1)} UTC ---`,
    `${clock(t0 - 1)} stage Getting the builder ready…`,
    `${clock(t0)} stage Building the first version…`,
    `${clock(t0 + 5)} note  Asking Claude Code…`,
    `${clock(t0 + 600)} stage The builder is checking its work…`,
    `${clock(t0 + 701)} stage The builder checked its work: 1 of 2 checks fail: own-tests.`,
    `--- Craft Anything 0.6.1: a run started ${day} ${clock(t0 + 995)} UTC ---`,
    `${clock(t0 + 995)} stage Getting the builder ready…`,
    `${clock(t0 + 1001)} stage Improving the build…`,
    `${clock(t0 + 1090)} note  Waiting for your answer: Which colour should the buttons be?`,
    '',
  ].join('\n'));
  // The builder's session: Claude Code's log in the lab's scratch ~/.claude, with this project as its working folder.
  const cwd = project;
  const logDir = path.join(home, '.claude', 'projects', cwd.replace(/[/.]/g, '-'));
  fs.mkdirSync(logDir, { recursive: true });
  const user = (text, at) => ({ type: 'user', timestamp: iso(at), cwd, message: { role: 'user', content: text } });
  const say = (text, at) => ({ type: 'assistant', timestamp: iso(at), cwd, message: { role: 'assistant', content: [{ type: 'text', text }] } });
  const use = (id, command, at) => ({ type: 'assistant', timestamp: iso(at), cwd, message: { role: 'assistant', content: [{ type: 'tool_use', id, name: 'Bash', input: { command, description: 'List the project' } }] } });
  const result = (id, at) => ({ type: 'user', timestamp: iso(at), cwd, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: '3 files' }] } });
  const log = path.join(logDir, Q + '.jsonl');
  fs.writeFileSync(log, jsonl([
    user('Build the plant list app for the garden.', t0),
    use('toolu_01', 'ls', t0 + 3), result('toolu_01', t0 + 4),
    say('First version is in place.', t0 + 650),
    user('Make the buttons bigger.', t0 + 1000),
    say('Done: the buttons are bigger.', t0 + 1100),
  ]));
  return { project, log, t0 };
}

(async () => {
  const { lab, port, stop, outDir } = await startLab(folder, { CONN_READER_CRAFT_ROOTS: (made) => path.join(made.home, 'craft-lab') });
  // CONN_READER_PORT names the lab's own port, so a command that serves the page (`add`) never looks at 8768, the owner's reader.
  const env = { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH, CONN_READER_CRAFT_ROOTS: path.join(lab.home, 'craft-lab'), CONN_READER_PORT: String(port) };
  const reader = path.join(lab.repo, 'setup', 'transcript-reader', 'reader.py');
  const run = (...args) => execFileSync('python3', ['-I', reader, ...args], { encoding: 'utf8', env, timeout: 240000 });
  const listed = () => fs.readFileSync(path.join(outDir, 'sessions.txt'), 'utf8').split('\n').filter(Boolean);
  try {
    const { project, log, t0 } = writeProject(lab.home, Date.now() / 1000);

    // The reader lists it by itself, with no `add`.
    check(!listed().includes(Q), 'before a rebuild the builder session is not listed');
    const said = run('rebuild');
    check(listed().includes(Q) && listed().filter((id) => id === Q).length === 1, 'a rebuild lists the Craft Anything builder session, once', said.split('\n').find((l) => l.includes('Craft Anything')) || '');
    run('rebuild');
    check(listed().filter((id) => id === Q).length === 1, 'and a second rebuild lists nothing again');
    const glance = JSON.parse(fs.readFileSync(path.join(outDir, 'glance.json'), 'utf8')).conversations.find((c) => c.id === Q);
    check(glance && glance.home === 'craft-anything' && glance.where === 'simple-gardenplan' && glance.title === 'Craft Anything · simple-gardenplan' && glance.pane === null,
      'the glance feed carries its title for Conn (home, where, title, no pane)', JSON.stringify(glance && { home: glance.home, where: glance.where, title: glance.title }));
    const watch = JSON.parse(fs.readFileSync(path.join(outDir, 'craft-watch.json'), 'utf8'));
    check(watch.files.includes(path.join(project, 'build-activity.log')) && watch.files.includes(path.join(project, 'craft.json')), 'the files the server watches beside the logs are named', JSON.stringify(watch.files.map((f) => path.basename(f))));

    const lite = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${Q}`;
    axi('open', 'about:blank');
    axi('emulate', '--viewport', '1000x900x1');
    axi('open', lite);
    await sleep(1500);
    ev(`localStorage.setItem('tr-live-follow', '0'); return true;`);
    axi('open', 'about:blank'); axi('open', lite);
    await until(`return { ok: document.querySelectorAll('#main .input').length > 0 };`, 'the conversation drawn', 40000);
    await sleep(800);

    const named = ev(`const o = [...document.querySelectorAll('select[name=session] option')].find((o) => o.value === ${JSON.stringify(Q)}); return o ? o.text : null;`);
    check(named && /Craft Anything · simple-gardenplan$/.test(named) && !/d1a2b3c4/.test(named), 'the session picker names it by its project, not by the start of its id', String(named));
    const head = ev(`const s = document.querySelector('.summary'); return s ? s.textContent : '';`);
    check(/^Craft Anything build · simple-gardenplan/.test(head) && !/No Herdr pane/.test(head), 'its header says it is a Craft Anything build and does not look for a Herdr pane', head.slice(0, 100));

    // The app's own lines: one row under each turn's message.
    const rows = ev(`return [...document.querySelectorAll('#main .applines')].map((b) => ({ head: b.querySelector('.fold .l').textContent, shown: !b.querySelector('.applines-list').hidden, lines: b.querySelectorAll('.app-row').length, cls: b.className }));`);
    check(rows.length === 2 && rows[0].lines === 6 && rows[1].lines === 3, 'both turns carry the app\'s lines in one row each, the second run\'s start on the second turn', JSON.stringify(rows.map((r) => r.lines)));
    check(rows[0] && /^\d+ lines from the app · /.test(rows[0].head) && rows[0].shown === false, 'the row says how many lines and the newest one, and starts folded', rows[0] && rows[0].head);
    check(rows[0] && /bad/.test(rows[0].cls), 'a failed check turns the row red in words too (class bad)', rows[0] && rows[0].cls);
    check(rows[1] && /ask/.test(rows[1].cls) && /Waiting for your answer/.test(rows[1].head), 'the question the app waits on is the second turn\'s newest line, in the ask colour', rows[1] && rows[1].head);
    ev(`document.querySelector('#main .applines .fold').click(); return true;`);
    const opened = ev(`const list = document.querySelector('#main .applines .applines-list'); return { shown: !list.hidden, rows: [...list.querySelectorAll('.app-row')].map((r) => [r.className.replace('app-row ', ''), r.querySelector('.m').textContent, r.querySelector('.l').textContent]) };`);
    check(opened.shown, 'a click opens every line');
    if (shots) { fs.mkdirSync(shots, { recursive: true }); axi('screenshot', path.join(shots, 'craft-open-light.png')); }
    const kinds = opened.rows.map((r) => r[0]);
    check(kinds.includes('k-stage') && kinds.includes('k-check') && kinds.includes('k-fail'), 'the stage, check and failed-check lines are there with their kinds', kinds.join(' '));
    check(opened.rows.some((r) => r[1] === '✗' && /own-tests · failed · 2 of 9 failed/.test(r[2])), 'the project\'s own check result is a line with its note', JSON.stringify(opened.rows.filter((r) => r[1] === '✗')));
    check(!opened.rows.some((r) => /Asking Claude Code/.test(r[2])), 'a line the transcript already says is left out');

    // The app writes its last line after the builder's log went quiet: the open page gets it with no help from the session log.
    const before = ev(`return document.querySelectorAll('#main .applines')[1].querySelector('.fold .l').textContent;`);
    const stamp = fs.statSync(log).mtimeMs;
    const wrote = Date.now();
    fs.appendFileSync(path.join(project, 'build-activity.log'), `${clock(Date.now() / 1000)} stage Ready: all 2 checks pass.\n`);
    await until(`return { ok: /Ready: all 2 checks pass/.test(document.querySelectorAll('#main .applines')[1].querySelector('.fold .l').textContent) };`, 'the new line on the open page', 60000);
    const took = Date.now() - wrote;
    check(fs.statSync(log).mtimeMs === stamp && before !== null, 'the app\'s line reached the open page though the session log did not change', `${took} ms from the write to the page`);

    // Narrow and dark.
    axi('emulate', '--viewport', '360x800x1');
    await sleep(800);
    const overflow = ev(`return { wide: document.documentElement.scrollWidth, inner: window.innerWidth };`);
    check(overflow.wide <= overflow.inner, 'no sideways scroll at 360 px', JSON.stringify(overflow));
    if (shots) axi('screenshot', path.join(shots, 'craft-open-360.png'));
    try { axi('emulate', '--color-scheme', 'dark'); await sleep(500); const color = ev(`const r = document.querySelector('#main .applines.ask .fold .l') || document.querySelector('#main .applines .fold .l'); return getComputedStyle(r).color;`);
      check(/^rgb/.test(color), 'the row is drawn in the dark scheme', color); if (shots) axi('screenshot', path.join(shots, 'craft-open-dark-360.png')); } catch (error) { check(false, 'the dark scheme drew', error.message); }

    // A session a person closed is not listed again by the next rebuild.
    run('close', Q);
    run('rebuild');
    check(!listed().includes(Q), 'a session closed by hand is not listed again by the next rebuild');
    run('add', Q);
    check(listed().includes(Q), 'and `add` lists it again');
    check(t0 > 0, 'the lab ran');
  } catch (error) {
    check(false, 'the run finished', error.message);
  }
  finish(stop);
})();
