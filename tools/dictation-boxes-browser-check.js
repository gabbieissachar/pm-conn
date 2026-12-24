#!/usr/bin/env node
'use strict';

// The dictation script on the reader's other text boxes, in a real browser (chrome-devtools-axi, headless) against lab copies of the reader's pages on free ports with a fake Herdr
// (nothing is typed into a real pane; the owner's reader is not touched). By hand, not part of any suite (it needs chrome-devtools-axi and a Chrome):
//
//   node tools/dictation-boxes-browser-check.js <new scratch folder> [screenshots folder]
//
// Part 1, the answer sheet (a lab reader serves a reply with six keyed cards): the "Write my own" box and a correction box get a mic under them when they get the focus, a press lands the
// words in the focused box and the sheet's own `input` handler saves the draft and its Send line, a sheet drawn again mid-press still gets the words (and the mic and the mirror follow
// the new copy), a box that is gone before the words arrive says so and keeps nothing, a press with no box gives the cancel and a short note, the "cannot use the microphone" note
// carries a button that asks Conn for System Settings (and only for a real click), Enter and Send during hands-free stop it and are not passed on, and nothing is sent.
// Part 2, the Tasks board (a lab home with typed asks, `e2e/board_lab.py`; skipped when this Mac has no Firstmate checkout with typed asks): the card's message box is a default box
// (the page is ready with no focus), the mic sits between the box and Add, the chip in the strip above, a press lands words and the composer saves its draft, and a click on Add during
// hands-free ends the press and is not passed on.
// Conn is replaced by a stand-in handler that records the messages. It reads the reader's helpers in `e2e/` and changes nothing under `setup/`.

const fs = require('fs');
const path = require('path');
const { spawn, execFileSync } = require('child_process');
const { make, freePort } = require('../setup/transcript-reader/e2e/axi');

const repo = path.resolve(__dirname, '..');
const READER = path.join(repo, 'setup', 'transcript-reader');
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'conn-dictation-boxes-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('conn-dictation-boxes-check');
const script = fs.readFileSync(path.join(repo, 'Resources', 'dictation', 'page.js'), 'utf8');

// chrome-devtools-axi drops an argument of about 900 characters: a script goes in as pieces and is evaluated in the page.
const inject = (text) => {
  ev(`window.__conn = ''; return true;`);
  for (let i = 0; i < text.length; i += 600) ev(`window.__conn += ${JSON.stringify(text.slice(i, i + 600))}; return window.__conn.length;`);
  return ev(`(0, eval)(window.__conn); return true;`);
};
const BRIDGE = `window.__msgs = []; window.webkit = { messageHandlers: { connDictation: { postMessage: (m) => window.__msgs.push(JSON.parse(JSON.stringify(m))) } } }; return true;`;
const event = (e) => ev(`window.__connDictation.event(${JSON.stringify(e)}); return true;`);
// What the page said, as "type" or "target:true": a stand-in for Conn's side of every press follows.
const sent = () => ev(`return window.__msgs.map(m => m.type + (m.type === 'target' ? ':' + m.on : ''));`);
const downJS = (id) => `document.getElementById('conn-dict-mic').dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: ${id}, bubbles: true })); return true;`;
const upJS = (id) => `document.getElementById('conn-dict-mic').dispatchEvent(new PointerEvent('pointerup', { button: 0, pointerId: ${id}, bubbles: true })); return true;`;
const speak = (id, settled, live = '', hands = false) => { ev(downJS(id)); event({ e: 'state', s: 'preparing', hands }); event({ e: 'state', s: 'listening', hands }); event({ e: 'text', settled, live }); };
const landWith = (id, words) => { ev(upJS(id)); event({ e: 'state', s: 'finishing', hands: false }); event({ e: 'done', text: words }); };
const shot = (name) => axi('screenshot', path.join(shots, name));
// The browser keeps its colour scheme and its size apart: every `emulate` names both, because one that names only the scheme puts the window back to its own size.
let viewport = '1000x900x1';
const setView = (v) => { viewport = v; axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); };
const both = async (name) => {
  axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); await sleep(400);
  shot(`${name}-light.png`);
  axi('emulate', '--viewport', viewport, '--color-scheme', 'dark'); await sleep(500);
  shot(`${name}-dark.png`);
  axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); await sleep(300);
};

const stopAll = [];
const stopEverything = () => { stopAll.forEach((f) => { try { f(); } catch (e) { /* gone */ } }); try { axi('stop'); } catch (e) { /* not running */ } };

// ------------------------------------------------------------------------------------------------------------------------------------------------------ part 1, the answer sheet
// The page's own helpers, defined once so that no expression is long: the box of a card (by its key), its "Write my own" button.
const HELPERS = `window.__t = { box: (k) => { const c = [...document.querySelectorAll('.card')].find((x) => { const e = x.querySelector('.key'); return e && e.textContent.trim() === k; }); return c && c.querySelector('textarea.other'); },
  own: (k) => { const b = window.__t.box(k); return b && [...b.closest('.card').querySelectorAll('button.opt')].find((x) => x.textContent === 'Write my own'); },
  draft: () => { const k = Object.keys(localStorage).find((x) => x.startsWith('tr-q:')); return k ? JSON.parse(localStorage.getItem(k)) : {}; } }; return true;`;
const W1 = 'Take the shared plugin and keep the old route for one more release';
const W2 = 'then run the lab tests again before anything moves';

async function sheetPart() {
  // The lab reader must publish no key file for Conn (server.js writes one at start unless this is 0); this check needs none.
  const { lab, page, stop, outDir } = await startLab(folder, { CONN_READER_CONN_ROUTE: '0' });
  stopAll.push(() => { stop(); });
  const logged = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/\n(?=(?:KEYS|PROMPT|TEXT) )/).filter((l) => /^(PROMPT|TEXT) /.test(l)).length : 0);
  const sentBefore = logged();
  const stamp = () => { try { return fs.statSync(path.join(outDir, 'prototype.html')).mtimeMs; } catch (e) { return 0; } };
  const log = path.join(lab.home, '.claude', 'projects', '-lab-crew-1', lab.crew[0] + '.jsonl');
  const reply = fs.readFileSync(path.join(READER, 'answer-sheet-fixtures', 'backtick-letters-in-cells-two-review-groups.md'), 'utf8');
  const before = stamp();
  const at = Date.now() / 1000 + 1;
  const iso = (s) => new Date(s * 1000).toISOString();
  fs.appendFileSync(log, [
    { type: 'user', uuid: 'u-boxes-1', timestamp: iso(at - 5), cwd: '/lab/crew-1', message: { role: 'user', content: 'Start the design' } },
    { type: 'assistant', timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'assistant', content: [{ type: 'text', text: reply }] } },
  ].map((r) => JSON.stringify(r) + '\n').join(''));
  for (let i = 0; i < 120 && stamp() === before; i += 1) await sleep(250);
  await sleep(500);
  await openPage(page, '1000x900x1');
  setView('1000x900x1');
  pick('crew-1'); await sleep(1500);
  const link = await until(`const card = [...document.querySelectorAll('#main .reply')].reverse().find(c => c.querySelector('a.btn.sheet')); return card ? { ok: true, href: card.querySelector('a.btn.sheet').getAttribute('href') } : { ok: false };`, 'the reply with its answer sheet link');
  axi('open', page.replace(/prototype\.html.*$/, '') + 'questionnaire.html' + link.href.slice(link.href.indexOf('#')));
  await until(`return { ok: document.querySelectorAll('.card .key').length >= 6 };`, 'the sheet page with its cards', 30000);
  await sleep(800);
  ev(BRIDGE); inject(script); await sleep(500); ev(HELPERS);

  // No box on the page, no focus: the script says hello and nothing else, and draws no mic.
  check((await sent()).join() === 'hello' && ev(`return !document.getElementById('conn-dict-mic');`), 'sheet: with no box focused the page says hello and nothing else (no box ready, no names read, no mic drawn)', JSON.stringify(await sent()));

  // "Write my own" shows its box and focuses it: the mic comes under it and the page says a press has somewhere to go.
  ev(`window.__t.own('P1').click(); return true;`); await sleep(400);
  const m1 = await sent();
  check(m1.includes('target:true') && !m1.some((t) => ['start', 'stop', 'cancel', 'settle'].includes(t)), 'sheet: a focused "Write my own" box tells Conn a press has a box, and starts nothing', JSON.stringify(m1));
  const geo = ev(`const b = __t.box('P1'), w = document.getElementById('conn-dict'), m = document.getElementById('conn-dict-mic'), l = document.getElementById('conn-dict-lang'), br = b.getBoundingClientRect(), mr = m.getBoundingClientRect(), lr = l.getBoundingClientRect(); return { after: b.nextElementSibling === w, focus: document.activeElement === b, mic: [mr.width, mr.height], gap: Math.round(mr.top - br.bottom), dl: Math.round(mr.left - br.left), chipRight: lr.left >= mr.right, chip: [lr.width, lr.height], inCard: !!w.closest('.card'), wide: document.documentElement.scrollWidth - innerWidth };`);
  check(geo.after && geo.focus && geo.inCard && geo.mic[0] === 38 && geo.mic[1] === 36 && geo.gap >= 0 && geo.gap <= 12 && geo.dl === 0 && geo.chipRight && geo.chip[1] === 36 && geo.wide <= 0, 'sheet: the mic and the chip sit on a line of their own under the focused box, 38 by 36, flush left, in the card, no sideways scroll', JSON.stringify(geo));
  check(ev(`return document.querySelectorAll('#conn-dict-mic').length;`) === 1, 'sheet: one mic on the page (a box that gets the focus takes it from the one before)');
  await both('sheet-1000-focused');
  setView('400x800x1'); await sleep(700);
  const narrow = ev(`const c = __t.box('P1').closest('.card').getBoundingClientRect(), m = document.getElementById('conn-dict-mic').getBoundingClientRect(), l = document.getElementById('conn-dict-lang').getBoundingClientRect(); return { wide: document.documentElement.scrollWidth - innerWidth, inside: m.left >= c.left && l.right <= c.right, w: innerWidth };`);
  check(narrow.wide <= 0 && narrow.inside, 'sheet: at 400 px the mic and the chip stay inside the card and nothing scrolls sideways', JSON.stringify(narrow));
  await both('sheet-400-focused');

  // The microphone note: a button that asks Conn for System Settings. A click the page's own scripts make is not a person's (nothing is sent); a real one is, and the note has no timer.
  event({ e: 'config', lang: 'en', chord: '⌘⇧Space', synthetic: false });
  event({ e: 'state', s: 'idle', note: 'Conn cannot use the microphone. Turn it on for Conn in System Settings.', warn: true, settings: true });
  const n1 = ev(`const n = document.getElementById('conn-dict-note'); const b = n.querySelector('button'); return { shown: !n.hidden, warn: n.classList.contains('cd-warn'), btn: b ? b.textContent : '', text: n.firstChild ? n.firstChild.textContent : '' };`);
  check(n1.shown && n1.warn && n1.btn === 'Open System Settings' && /microphone/.test(n1.text), 'sheet: the denied note shows its words and an "Open System Settings" button', JSON.stringify(n1));
  await both('sheet-400-denied-note');
  ev(`document.querySelector('#conn-dict-note button').click(); return true;`);
  check(!(await sent()).includes('openSettings'), 'sheet: a click the page\'s own script makes on that button says nothing to Conn');
  setView('1000x900x1'); await sleep(500);
  event({ e: 'config', lang: 'en', chord: '⌘⇧Space', synthetic: true });
  ev(`document.querySelector('#conn-dict-note button').click(); return true;`);
  check((await sent()).filter((t) => t === 'openSettings').length === 1, 'sheet: a real click on it asks Conn for System Settings, once');
  await sleep(9500);
  check(ev(`const n = document.getElementById('conn-dict-note'); return !n.hidden && !!n.querySelector('button');`), 'sheet: the note and its button are still there after 9 seconds (no timer)');
  event({ e: 'note', text: '', warn: false });
  check(ev(`return document.getElementById('conn-dict-note').hidden;`), 'sheet: Conn clears the note (the microphone is on) and it goes');

  // A press into the focused box: the words go there, the sheet's own handler saves the draft and its Send line.
  ev(`__t.box('P1').focus(); return true;`);
  speak(41, W1.slice(0, 40), W1.slice(40));
  check((await sent()).slice(-1)[0] === 'start', 'sheet: a press on the mic tells Conn to start');
  const mid = ev(`const m = document.querySelector('.conn-dict-mirror'), b = __t.box('P1'); if (!m) return { mirror: false }; const r = m.getBoundingClientRect(), q = b.getBoundingClientRect(), R = (v) => Math.round(v * 10) / 10; return { mirror: true, dl: R(r.left - q.left), dt: R(r.top - q.top), dw: R(r.width - q.width), dh: R(r.height - q.height), fill: getComputedStyle(b).webkitTextFillColor, on: document.getElementById('conn-dict-mic').getAttribute('data-on'), live: m.querySelectorAll('.cd-live').length };`);
  check(mid.mirror && Math.abs(mid.dl) <= 0.5 && Math.abs(mid.dt) <= 0.5 && Math.abs(mid.dw) <= 0.5 && Math.abs(mid.dh) <= 0.5 && mid.fill.includes('0, 0, 0, 0') && mid.on === '1' && mid.live === 1, 'sheet: while listening a mirror draws the box\'s text exactly over it, the box\'s own text is hidden, the mic is on', JSON.stringify(mid));
  // The page scrolls under a press (a long sheet): the mirror follows the box.
  ev(`document.body.style.paddingBottom = '1800px'; window.scrollTo(0, 120); return window.scrollY;`); await sleep(300);
  const scrolled = ev(`const m = document.querySelector('.conn-dict-mirror').getBoundingClientRect(), q = __t.box('P1').getBoundingClientRect(); window.scrollTo(0, 0); return { y: Math.round(q.top), dt: Math.round((m.top - q.top) * 10) / 10 };`);
  check(Math.abs(scrolled.dt) <= 0.5, 'sheet: when the page scrolls during a press the mirror stays on the box', JSON.stringify(scrolled));
  ev(`document.body.style.paddingBottom = ''; return true;`);
  landWith(41, W1);
  await sleep(300);
  const l1 = ev(`const b = __t.box('P1'); return { value: b.value, mirrors: document.querySelectorAll('.conn-dict-mirror').length, fill: getComputedStyle(b).webkitTextFillColor, draft: __t.draft(), line: document.getElementById('line').textContent, on: document.getElementById('conn-dict-mic').getAttribute('data-on') };`);
  check(l1.value === W1 && l1.mirrors === 0 && !l1.fill.includes('0, 0, 0, 0') && l1.on === '0', 'sheet: release lands the words in the box, the mirror goes, the box draws its own text', JSON.stringify({ ...l1, line: undefined }));
  check(l1.draft.P1 === W1 && l1.line.includes(W1), 'sheet: the sheet\'s own input handler saved the draft and its Send line shows the words', JSON.stringify({ draft: l1.draft, line: l1.line.slice(0, 120) }));

  // The sheet draws itself again mid-press (a pick on another card does): the words land in the new copy of the box, and the mic and the mirror follow it.
  ev(`window.__old = __t.box('P1'); __t.box('P1').focus(); return true;`);
  speak(42, W2.slice(0, 20), W2.slice(20));
  ev(`const c = [...document.querySelectorAll('.card')].find((x) => x !== window.__old.closest('.card') && x.querySelector('button.opt')); window.__other = c; c.querySelector('button.opt').click(); return true;`);
  await sleep(300);
  const re1 = ev(`const b = __t.box('P1'); return { gone: !window.__old.isConnected, fresh: b !== window.__old, value: b.value, hidden: b.hidden };`);
  check(re1.gone && re1.fresh && !re1.hidden, 'sheet: a pick on another card draws the sheet again: the box under the press is a new element, still shown with its saved words', JSON.stringify(re1));
  event({ e: 'text', settled: W2.slice(0, 30), live: W2.slice(30) });
  await sleep(200);
  const re2 = ev(`const b = __t.box('P1'), m = document.querySelector('.conn-dict-mirror'), w = document.getElementById('conn-dict'); const r = m ? m.getBoundingClientRect() : null, q = b.getBoundingClientRect(); return { mirror: !!m, dl: r && Math.round((r.left - q.left) * 10) / 10, dt: r && Math.round((r.top - q.top) * 10) / 10, mic: !!w && b.nextElementSibling === w, on: w && document.getElementById('conn-dict-mic').getAttribute('data-on'), mirrors: document.querySelectorAll('.conn-dict-mirror').length, value: b.value };`);
  check(re2.mirror && re2.mirrors === 1 && Math.abs(re2.dl) <= 0.5 && Math.abs(re2.dt) <= 0.5 && re2.mic && re2.on === '1' && re2.value === `${W1} ${W2}`, 'sheet: the next words go into the new box, the mirror and the lit mic move over to it', JSON.stringify(re2));
  landWith(42, W2);
  await sleep(300);
  const re3 = ev(`const b = __t.box('P1'); return { value: b.value, draft: __t.draft(), mirrors: document.querySelectorAll('.conn-dict-mirror').length, on: document.getElementById('conn-dict-mic').getAttribute('data-on') };`);
  check(re3.value === `${W1} ${W2}` && re3.draft.P1 === `${W1} ${W2}` && re3.mirrors === 0 && re3.on === '0' && !(await sent()).includes('cancel'), 'sheet: the words stand in the new box and the draft, nothing was cancelled', JSON.stringify(re3));

  // The same redraw under a hands-free press: the "Listening, hands-free" line (how to stop) is drawn again beside the new box, so the person still reads it.
  ev(`window.__old = __t.box('P1'); __t.box('P1').focus(); return true;`);
  speak(46, 'hands free redraw', '', true);
  const hint1 = ev(`const n = document.getElementById('conn-dict-note'); return { shown: !!n && !n.hidden, text: n ? n.textContent : '' };`);
  ev(`const c = [...document.querySelectorAll('.card')].find((x) => x !== window.__old.closest('.card') && x.querySelector('button.opt')); c.querySelector('button.opt').click(); return true;`);
  await sleep(300);
  event({ e: 'text', settled: 'hands free redraw', live: ' and on' });          // the next words arrive: the page brings the mic and the note to the new box
  await sleep(200);
  const hint2 = ev(`const b = __t.box('P1'), n = document.getElementById('conn-dict-note'), m = document.getElementById('conn-dict-mic'); return { fresh: b !== window.__old, shown: !!n && n.isConnected && !n.hidden, text: n ? n.textContent : '', hands: m ? m.getAttribute('data-hands') : null };`);
  check(hint1.shown && /Listening, hands-free/.test(hint1.text) && hint2.fresh && hint2.shown && /Listening, hands-free/.test(hint2.text) && hint2.hands === '1', 'sheet: a sheet drawn again under a hands-free press shows the hint (how to stop) beside the new box too', JSON.stringify({ hint1, hint2 }));
  event({ e: 'state', s: 'finishing', hands: false }); event({ e: 'done', text: 'hands free redraw' });
  await sleep(300);

  // The box is gone before the words arrive (the page drew the sheet again without its card) and no other box takes them: the page says so and keeps nothing.
  ev(`__t.box('P1').focus(); return true;`);
  speak(43, 'these words have nowhere to go');
  ev(`__t.box('P1').closest('.card').remove(); return true;`);
  event({ e: 'text', settled: 'these words have nowhere to go now', live: '' });
  // The mic went with the card, so this press ends the way a chord press does: Conn says finishing, then the words.
  event({ e: 'state', s: 'finishing', hands: false }); event({ e: 'done', text: 'these words have nowhere to go now' });
  await sleep(300);
  const gone = ev(`const t = document.getElementById('conn-dict-toast'); return { toast: !!t && !t.hidden ? t.textContent : '', warn: !!t && t.classList.contains('cd-warn'), mirrors: document.querySelectorAll('.conn-dict-mirror').length, anyBox: [...document.querySelectorAll('textarea')].some((x) => /nowhere/.test(x.value)) };`);
  check(/^The box closed before your words arrived, so they were not kept\./.test(gone.toast) && gone.warn && gone.mirrors === 0 && !gone.anyBox, 'sheet: a box gone before its words arrive: the page says so (a note at the foot of the window) and no box got them', JSON.stringify(gone));
  await both('sheet-1000-toast');
  // Draw the sheet again (a pick on the third card) so the box comes back, with the draft it held.
  ev(`document.querySelectorAll('.card')[2].querySelector('button.opt').click(); return true;`); await sleep(400);

  // A press with no box focused: nowhere to go, so Conn is told to cancel at once and the page says what to do.
  ev(`if (document.activeElement && document.activeElement.blur) document.activeElement.blur(); return true;`); await sleep(300);
  const m2 = await sent();
  check(m2.filter((t) => t.startsWith('target:')).slice(-1)[0] === 'target:false', 'sheet: with no box focused the page tells Conn there is no box for a press', JSON.stringify(m2.filter((t) => t.startsWith('target:'))));
  ev(`window.__msgs.length = 0; return true;`);
  event({ e: 'state', s: 'preparing', hands: false });
  const none = ev(`return { notes: [...document.querySelectorAll('.conn-dict-note, #conn-dict-toast')].filter((n) => !n.hidden).map((n) => n.textContent), mirrors: document.querySelectorAll('.conn-dict-mirror').length };`);
  check((await sent()).join() === 'cancel' && none.notes.some((n) => /Click in a text box first/.test(n)) && none.mirrors === 0, 'sheet: a press Conn starts with no box focused is cancelled at once, with "Click in a text box first"', JSON.stringify({ sent: await sent(), none }));

  // A correction card's box (the markup of `correctionCard` in the sheet page): the same box, found by its card's key.
  ev(`const c = document.createElement('div'), q = document.createElement('div'), k = document.createElement('span'), t = document.createElement('textarea'); c.className = 'card'; c.id = 'lab-correction'; q.className = 'q'; k.className = 'key done'; k.textContent = 'P9'; q.append(k, 'Already answered. Correct it? (optional)'); t.className = 'other'; t.placeholder = 'Leave empty to keep P9 as read'; c.append(q, t); document.getElementById('main').append(c); t.focus(); return true;`); await sleep(300);
  const corr = ev(`const b = document.querySelector('#lab-correction textarea'); return { mic: b.nextElementSibling && b.nextElementSibling.id === 'conn-dict', only: document.querySelectorAll('#conn-dict-mic').length };`);
  check(corr.mic && corr.only === 1, 'sheet: a correction box gets the mic under it too, and the one before lets go of it', JSON.stringify(corr));
  speak(44, 'Read P9 as the second route');
  landWith(44, 'Read P9 as the second route');
  await sleep(300);
  check(ev(`return document.querySelector('#lab-correction textarea').value;`) === 'Read P9 as the second route', 'sheet: a press lands its words in the correction box');

  // Hands-free into a sheet box: Enter in the box and a click on Send end it and are not passed on (Send would type the answers into the pane).
  ev(`__t.box('P1').focus(); return true;`);
  speak(45, 'send nothing yet', '', true);
  ev(`window.__msgs.length = 0; return true;`);
  const enter = ev(`const k = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }); __t.box('P1').dispatchEvent(k); return { prevented: k.defaultPrevented, last: window.__msgs.map((m) => m.type) };`);
  check(enter.prevented && enter.last.join() === 'finish', 'sheet: Enter in the box during hands-free asks Conn to finish and is stopped before the page', JSON.stringify(enter));
  const sendClick = ev(`const s = document.getElementById('send'); if (s.disabled) return { skipped: true }; let reached = false; const peek = () => { reached = true; }; s.addEventListener('click', peek); window.__msgs.length = 0; s.click(); s.removeEventListener('click', peek); return { reached, last: window.__msgs.map((m) => m.type) };`);
  check(sendClick.skipped || (!sendClick.reached && sendClick.last.join() === 'finish'), 'sheet: a click on Send during hands-free asks Conn to finish and the sheet never sees it' + (sendClick.skipped ? ' (Send was off in this lab, so there was nothing to stop)' : ''), JSON.stringify(sendClick));
  event({ e: 'state', s: 'finishing', hands: false }); event({ e: 'done', text: 'send nothing yet' });
  await sleep(300);
  check(logged() === sentBefore, 'sheet: nothing was sent to the lab pane by any of it');
  ev(`window.__connDictation = undefined; return true;`);
}

// ------------------------------------------------------------------------------------------------------------------------------------------------------ part 2, the Tasks board
async function boardPart() {
  const bf = fs.mkdtempSync(path.join(path.dirname(folder), `${path.basename(folder)}-board-`));
  let lab;
  try { lab = JSON.parse(execFileSync('python3', ['-I', path.join(READER, 'e2e', 'board_lab.py'), bf], { cwd: '/private/tmp', encoding: 'utf8', timeout: 240000 }).trim().split('\n').pop()); }
  catch (error) {
    if (error.status === 3) { process.stdout.write('SKIP  board: no Firstmate checkout with typed asks on this Mac\n'); return; }
    check(false, 'board: the lab was made', String(error.stderr || error.message).slice(-300));
    return;
  }
  const port = await freePort();
  const out = fs.openSync(path.join(bf, 'server.log'), 'a');
  const server = spawn('node', [path.join(READER, 'e2e', 'board-lab-server.js'), repo, String(port)], { stdio: ['ignore', out, out],
    env: { ...process.env, CONN_READER_BOARD_CONFIG: lab.config, CONN_READER_BOARD_CACHE: lab.cache, CONN_READER_BOARD_WORKERS: path.join(lab.conf, 'board-workers.json'), LAB_OUT: lab.out, LAB_HIDDEN: lab.hidden, LAB_HERDR: lab.herdr } });
  stopAll.push(() => server.kill());
  let up = false;
  for (let i = 0; i < 50 && !up; i += 1) { try { const r = await fetch(`http://127.0.0.1:${port}/setup/transcript-reader/board/`); up = r.ok || r.status === 403; } catch (e) { /* not yet */ } if (!up) await sleep(200); }
  check(up, 'board: the lab board server answers');
  const promptsOf = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/^(?=PROMPT)/m) : []).filter((l) => /^PROMPT/.test(l)).length;
  const promptsBefore = promptsOf();
  axi('open', 'about:blank'); setView('1100x900x1');
  axi('open', `http://127.0.0.1:${port}/setup/transcript-reader/board/?run=${Date.now()}#s=leader-lab&t=alpha-route/Z1`);
  await until(`return { ok: !!document.querySelector('.sheet .cmp-row > textarea') };`, 'the sheet with its message box', 90000);
  await sleep(800);
  ev(BRIDGE); inject(script); await sleep(500);
  const m0 = await sent();
  check(m0[0] === 'hello' && m0.includes('target:true'), 'board: the card\'s message box is the page\'s own box: the page is ready for a press with no focus on it', JSON.stringify(m0));
  const row = ev(`const r = document.querySelector('.cmp-row'); return [...r.children].map((e) => e.id || e.tagName.toLowerCase() + (e.className ? '.' + e.className : '')).join(',');`);
  check(/^textarea,conn-dict,button\.alt,button\.go$/.test(row), 'board: the mic sits between the box and Add', row);
  const acts = ev(`const a = document.querySelector('.cmp-acts'), l = document.getElementById('conn-dict-lang'); return { chip: l && l.parentNode === a, before: l && l.nextElementSibling ? l.nextElementSibling.textContent : '', cls: l && l.className, h: l && l.getBoundingClientRect().height };`);
  check(acts.chip && acts.before === 'Copy' && acts.cls === 'cd-inline' && acts.h <= 22, 'board: the EN chip sits in the strip above the box, before Copy', JSON.stringify(acts));
  const g = ev(`const b = document.querySelector('.cmp-row > textarea').getBoundingClientRect(), m = document.getElementById('conn-dict-mic').getBoundingClientRect(), a = document.querySelector('.cmp-row .alt').getBoundingClientRect(); return { mic: [m.width, m.height], gapL: Math.round(m.left - b.right), gapR: Math.round(a.left - m.right), dBottom: Math.round(Math.abs(b.bottom - m.bottom)), add: a.height, wide: document.documentElement.scrollWidth - innerWidth };`);
  check(g.mic[0] === 38 && g.mic[1] === 36 && g.gapL >= 0 && g.gapL <= 12 && g.gapR >= 0 && g.gapR <= 12 && g.dBottom <= 2 && g.wide <= 0, 'board: the mic is 38 by 36, a few points from the box and from Add, on the box\'s bottom edge, no sideways scroll', JSON.stringify(g));
  await both('board-1100-mic');
  event({ e: 'config', lang: 'en', chord: '⌘⇧Space', synthetic: true });
  ev(`document.querySelector('.cmp-row > textarea').value = 'Z1: '; document.querySelector('.cmp-row > textarea').dispatchEvent(new Event('input', { bubbles: true })); return true;`);
  speak(51, W1.slice(0, 40), W1.slice(40));
  const bm = ev(`const m = document.querySelector('.conn-dict-mirror'), b = document.querySelector('.cmp-row > textarea'); if (!m) return { mirror: false }; const r = m.getBoundingClientRect(), q = b.getBoundingClientRect(); return { mirror: true, dl: Math.round((r.left - q.left) * 10) / 10, dt: Math.round((r.top - q.top) * 10) / 10, dw: Math.round((r.width - q.width) * 10) / 10, parent: m.parentNode === document.body };`);
  check(bm.mirror && Math.abs(bm.dl) <= 0.5 && Math.abs(bm.dt) <= 0.5 && Math.abs(bm.dw) <= 0.5, 'board: while listening a mirror sits exactly over the card\'s message box', JSON.stringify(bm));
  landWith(51, W1);
  await sleep(300);
  const b1 = ev(`const b = document.querySelector('.cmp-row > textarea'); let d = {}; try { d = JSON.parse(sessionStorage.getItem('tb-drafts') || '{}'); } catch (e) { /* none */ } return { value: b.value, drafts: Object.values(d).map((x) => x.text), mirrors: document.querySelectorAll('.conn-dict-mirror').length, sendOff: document.querySelector('.cmp .go').disabled };`);
  check(b1.value === `Z1: ${W1}` && b1.drafts.includes(`Z1: ${W1}`) && b1.mirrors === 0, 'board: the words land after what was there, and the composer saved its draft (its own input handler ran)', JSON.stringify(b1));
  check(b1.sendOff, 'board: Send is still off (the lab sends nothing) and nothing pressed it');
  // Hands-free: a click on Add (the box's own button) ends the press and is not passed on, so no comment is added with half the words.
  const addState = ev(`const a = document.querySelector('.cmp-row .alt'); return { off: a.disabled, batch: document.querySelectorAll('.cmp-batch li').length };`);
  speak(52, 'and one more thing', '', true);
  ev(`window.__msgs.length = 0; return true;`);
  const add = ev(`const a = document.querySelector('.cmp-row .alt'); if (a.disabled) return { skipped: true }; let reached = false; const peek = () => { reached = true; }; a.addEventListener('click', peek); a.click(); a.removeEventListener('click', peek); return { reached, last: window.__msgs.map((m) => m.type), batch: document.querySelectorAll('.cmp-batch li').length };`);
  check(!add.skipped && !add.reached && add.last.join() === 'finish' && add.batch === addState.batch, 'board: a click on Add during hands-free asks Conn to finish and the composer never sees it (nothing is added)', JSON.stringify({ add, addState }));
  event({ e: 'state', s: 'finishing', hands: false }); event({ e: 'done', text: 'and one more thing' });
  await sleep(300);
  check(ev(`return document.querySelector('.cmp-row > textarea').value;`) === `Z1: ${W1} and one more thing`, 'board: the press ends and its words stand in the box, the composer unsent');
  check(promptsOf() === promptsBefore, 'board: nothing was typed into the lab pane by any of it');
}

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  await sheetPart();
  await boardPart();
  finish(stopEverything);
})().catch((e) => { process.stdout.write(`FAIL  ${e.stack || e.message}\n`); try { stopEverything(); } catch (x) { /* gone */ } process.exit(1); });
