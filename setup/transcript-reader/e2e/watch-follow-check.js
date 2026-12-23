#!/usr/bin/env node
'use strict';

// Watch columns stay on their own conversation, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr (nothing real is
// touched, typed or sent). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/watch-follow-check.js <scratch folder> [screenshots folder]
//
// What the owner met (2026-11-18). Watch, three columns, headers leader-platformkit,
// leader-demo, leader-ops; the first and third columns showed leader-demo's conversation, and all three message boxes said "To leader-demo", so a message typed in the
// leader-ops column would have gone to leader-demo. Cause: a Watch column is the reader's lite page, and the lite page follows the pane Herdr has focused when its Follow switch is on.
// The switch is one setting (`tr-live-follow`) in the browser's storage, shared by every lite page of the reader's address, and each column draws the switch in its header: one press
// (or one left from earlier) and every column that loads afterwards follows Herdr, so the next click on an agent in Conn moved the columns' conversations to that agent.
//
// The lab has three crew panes (crew-1, crew-2, crew-3), each with its own conversation, and the three pages open as the columns do (`?conn=<n>&watch=1#s=<session>`, 500 px wide).
// The setting is already on in the browser's storage, as an earlier press left it. The run moves Herdr's focus between the panes and asserts, for every column, that its page,
// its message box and its address name the one conversation the column was opened on; that a column loaded again (as Conn does for a column that changes conversation) is the
// same; that a message typed in the middle column reaches that column's pane and no other; and that a Watch column offers no Follow switch at all.
// On the reader before the change the focus moves took the first and third columns to the pane Herdr had focused, which is the reproduction.

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-watch-follow-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, finish, sleep } = make('reader-watch-follow-check');

const STATE = `const q = i => document.getElementById(i); const pill = q('follow-quick');
  const controls = [...document.querySelectorAll('button')].filter(b => /^Follow Herdr$/.test(b.textContent));
  return { ok: true, title: document.title, dock: q('dock-status').textContent, hash: location.hash, stored: localStorage.getItem('tr-live-follow'),
    pill: pill ? { hidden: pill.hidden, pressed: pill.getAttribute('aria-pressed') } : null,
    controls: controls.map(b => ({ hidden: b.hidden, pressed: b.getAttribute('aria-pressed') })) };`;

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, port, stop } = await startLab(folder);
  try {
    const crew = lab.crew.slice(0, 3);
    const lite = (conn, n) => `http://localhost:${port}/setup/transcript-reader/out/live/index.html?conn=${conn}&watch=1#s=${crew[n - 1]}`;
    const drawn = `return { ok: document.querySelectorAll('#main .reply').length > 0 };`;
    const setFocus = (pane) => { const w = JSON.parse(fs.readFileSync(lab.world, 'utf8')); w.sessions[0].focused = pane; fs.writeFileSync(lab.world, JSON.stringify(w, null, 1)); };
    const prompts = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/^(?=PROMPT)/m) : []).filter((l) => /^PROMPT/.test(l));
    // The tab a column's page is in: its address carries ?conn=<n>.
    const tabOf = (conn) => {
      const line = axi('pages').split('\n').find((l) => new RegExp(`conn=${conn}&watch=1`).test(l));
      if (!line) throw new Error(`no tab for conn=${conn}`);
      return line.trim().split(',')[0];
    };
    const columns = {};         // n -> the conn number its page was last loaded with
    const stateOf = (n) => { axi('selectpage', tabOf(columns[n])); return ev(STATE); };
    const name = (n) => `crew-${n}`;
    const onOwn = (n, s) => s.dock.startsWith(`To ${name(n)} `) && s.title.startsWith(name(n)) && s.hash.startsWith('#s=' + crew[n - 1].slice(0, 8));

    // The setting is on in this browser already (an earlier Follow press left it there; every lite page of this address shares it).
    axi('open', 'about:blank');
    axi('newpage', lite(1, 1)); columns[1] = 1;
    axi('emulate', '--viewport', '500x800x1');
    await until(drawn, 'column 1 drawn', 40000);
    ev(`localStorage.setItem('tr-live-follow', '1'); return true;`);
    for (const n of [2, 3]) {
      axi('newpage', lite(n, n)); columns[n] = n;
      axi('emulate', '--viewport', '500x800x1');
      await until(drawn, `column ${n} drawn`, 40000);
    }
    // Column 1 loads again, as Conn loads a column whose conversation was replaced, now with the setting on.
    axi('selectpage', tabOf(1));
    ev(`location.href = ${JSON.stringify(lite(11, 1))}; return true;`); columns[1] = 11;
    await until(`return { ok: location.search.includes('conn=11') && document.querySelectorAll('#main .reply').length > 0 };`, 'column 1 again', 40000);
    await sleep(3000);

    let s = [1, 2, 3].map(stateOf);
    check([1, 2, 3].every((n) => onOwn(n, s[n - 1])), 'three columns open, each on its own conversation (page title, message box and address)', JSON.stringify(s.map((x) => [x.title, x.dock, x.hash])));

    // Herdr's focus moves to crew-2's pane (the person clicked that agent): no column leaves its conversation.
    setFocus('w3:p2'); await sleep(7000);
    s = [1, 2, 3].map(stateOf);
    check([1, 2, 3].every((n) => onOwn(n, s[n - 1])), 'Herdr focusing crew-2 moves no column: each still shows its own conversation, message box and address', JSON.stringify(s.map((x) => [x.title, x.dock, x.hash])));
    axi('selectpage', tabOf(columns[3])); axi('screenshot', path.join(shots, '1-after-focus-crew-2.png'));

    // And again, to another pane.
    setFocus('w3:p3'); await sleep(7000);
    s = [1, 2, 3].map(stateOf);
    check([1, 2, 3].every((n) => onOwn(n, s[n - 1])), 'Herdr focusing crew-3 moves none either', JSON.stringify(s.map((x) => [x.title, x.dock, x.hash])));

    // A column that is loaded again (a new ?conn=, as Conn does for a column that changes conversation) opens on its conversation and stays there.
    axi('selectpage', tabOf(columns[3]));
    ev(`location.href = ${JSON.stringify(lite(77, 3))}; return true;`); columns[3] = 77;
    await until(`return { ok: location.search.includes('conn=77') && document.querySelectorAll('#main .reply').length > 0 };`, 'column 3 again', 40000);
    setFocus('w3:p1'); await sleep(7000);
    s = [1, 2, 3].map(stateOf);
    check([1, 2, 3].every((n) => onOwn(n, s[n - 1])), 'a column loaded again opens on its conversation and stays on it while Herdr moves', JSON.stringify(s.map((x) => [x.title, x.dock, x.hash])));

    // The message box of the middle column reaches that column's pane and no other (before the change this column had followed Herdr to another pane, so its box aimed there).
    axi('selectpage', tabOf(columns[2]));
    ev(`const b = document.getElementById('dock-text'); b.value = 'column two message'; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    ev(`document.getElementById('dock-send').click(); return true;`); await sleep(600);       // Send: the box is held through the Undo window
    ev(`document.getElementById('dock-add').click(); return true;`);                          // Now: the message goes at once
    for (let i = 0; i < 60 && prompts().length === 0; i++) await sleep(250);
    const sent = prompts();
    check(sent.length === 1 && /^PROMPT \S+ w3:p2 /.test(sent[0]) && /column two message/.test(sent[0]), 'a message typed in the crew-2 column reaches crew-2\'s pane and nothing else', JSON.stringify(sent.map((x) => x.split('\n')[0].slice(0, 80))));

    // A Watch column offers no Follow switch (the column is pinned to its conversation), and none of them follows.
    check(s.every((x) => !x.pill || x.pill.hidden), 'no column draws the Follow switch in its folded header', JSON.stringify(s.map((x) => x.pill)));
    check(s.every((x) => x.controls.every((c) => c.hidden)), 'no column draws Follow Herdr among its controls', JSON.stringify(s.map((x) => x.controls)));
    check(s.every((x) => x.pill === null || x.pill.pressed !== 'true'), 'and none of them is following', JSON.stringify(s.map((x) => x.pill && x.pill.pressed)));
  } catch (error) {
    check(false, 'the run finished', error.message);
  } finally {
    finish(stop);
  }
})();
