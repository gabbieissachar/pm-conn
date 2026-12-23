#!/usr/bin/env node
'use strict';

// A hidden Watch column can be sent a message (Conn item 072b), in a real browser (chrome-devtools-axi) against a lab copy of the reader on its own port with a fake Herdr
// (nothing is typed into a real pane; the owner's server is not touched). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/hidden-send-check.js <new scratch folder> [screenshots folder]
//
// Conn hides a Watch column by giving its lite page a blur and making it inert (Sources/Conn/Web.swift, `hideLiteScript`); since 2026-11-27 the page's message bar (`#dock`, a child
// of `body`) is left out of it. This run takes that very script from Web.swift, runs it on the lite page of a lab conversation opened as a Watch column opens it (?watch=1) and looks at:
//   1. the page before and after: the conversation, the header and every other child of body are blurred and inert, the message bar is sharp and takes the pointer;
//   2. a real message: the box is filled and Send clicked with real pointer events (what the page does with a click on an inert element, it would do for a person), and the fake Herdr
//      logs the text the pane was given (the page's own Send, with the checks the reader's server makes);
//   3. a child the page adds later is covered as it appears; the page keeps its conversation behind the blur;
//   4. showing the column again: every blur and every inert gone, the page as it was;
//   5. a page with no `#dock` (any other page) gets the whole-page blur and gives it back.

const fs = require('fs');
const path = require('path');
const { execFile } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-hidden-send-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, finish, sleep } = make('reader-hidden-send-check');
const curl = (argv) => new Promise((resolve) => execFile('curl', ['-s', '--max-time', '120', ...argv], { maxBuffer: 1 << 28 }, (e, out) => resolve(e ? '' : String(out))));

// The two scripts as Conn has them.
const swift = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'Sources', 'Conn', 'Web.swift'), 'utf8');
const script = (name) => {
  const m = swift.match(new RegExp(`static let ${name} = """\\n([\\s\\S]*?)\\n    """`));
  if (!m) throw new Error(`Web.swift has no ${name}`);
  return m[1].replace(/^ {4}/gm, '');
};
// chrome-devtools-axi drops an argument of about 1000 characters: a script goes in as pieces and is evaluated in the page.
const inject = (text) => {
  ev(`window.__conn = ''; return true;`);
  for (let i = 0; i < text.length; i += 600) ev(`window.__conn += ${JSON.stringify(text.slice(i, i + 600))}; return window.__conn.length;`);
  return ev(`return (0, eval)(window.__conn);`);
};
const run = (name) => inject(script(name));

// What the page says about itself (installed in the page after each load): which children of body are blurred and inert, whether the message bar is, and what a pointer lands on.
const HELPERS = `(() => {
  const blurred = (e) => getComputedStyle(e).filter.indexOf('blur') >= 0;
  window.__state = () => {
    const dock = document.getElementById('dock');
    const others = [...document.body.children].filter((e) => !/^(SCRIPT|STYLE|LINK|META)$/.test(e.tagName) && e !== dock);
    return { loose: others.filter((e) => !e.inert).map((e) => e.id || e.tagName), others: others.length, blurred: others.filter(blurred).length, inert: others.filter((e) => e.inert).length, marked: document.querySelectorAll('[data-conn-hidden]').length,
      dockBlurred: blurred(dock), dockInert: dock.inert, dockEvents: getComputedStyle(dock).pointerEvents, dockShown: !dock.hidden, htmlBlurred: blurred(document.documentElement),
      bodyInert: document.body.inert, mainEvents: getComputedStyle(document.getElementById('main')).pointerEvents };
  };
  window.__late = () => { const d = document.getElementById('late-child'); return { blurred: blurred(d), inert: d.inert, marked: d.hasAttribute('data-conn-hidden') }; };
  window.__hit = () => {
    const r = document.getElementById('dock-text').getBoundingClientRect(), m = document.getElementById('main').getBoundingClientRect();
    const onBox = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2), onMain = document.elementFromPoint(m.left + m.width / 2, m.top + 40);
    return { box: onBox && onBox.id, main: onMain && (onMain.id || onMain.tagName), mainInside: !!(onMain && document.getElementById('main').contains(onMain)) };
  };
  return true;
})()`;
const state = () => ev(`return window.__state();`);
// A real click needs the control's accessible name; the box is "Message <the conversation's name>", and Send is off until there is something to send.
// The page draws itself again between a snapshot and the call that uses it (a new snapshot generation): the control is looked up again and the call retried a few times.
const act = async (role, name, verb, ...rest) => {
  for (let attempt = 1; ; attempt += 1) {
    const uid = uidOf(role, name);
    if (!uid) throw new Error(`no ${role} "${name}" that is on`);
    try { axi(verb, '@' + uid, ...rest); return; } catch (error) { if (attempt >= 5 || !/STALE_REF|did not become interactive/.test(error.message)) throw error; await sleep(400); }
  }
};
const uidOf = (role, name) => (axi('snapshot').split('\n').find((l) => l.includes(`${role} "${name}`) && !/\bdisabled\b/.test(l.replace(/disableable/, ''))) || '').match(/uid=(\S+)/)?.[1];

(async () => {
  const { lab, port, stop } = await startLab(folder, {});
  const sid = lab.crew[0];
  const base = `http://localhost:${port}`;
  const live = `${base}/setup/transcript-reader/out/live/index.html`;
  fs.mkdirSync(shots, { recursive: true });
  let token;
  for (let i = 0; i < 60 && !token; i += 1) { token = ((await curl([live])).match(/name="reader-token" content="([^"]*)"/) || [])[1]; if (!token) await sleep(2000); }
  await curl(['-X', 'POST', '-H', `x-transcript-reader-token: ${token}`, '-H', 'content-type: application/json', '-H', `origin: ${base}`, '-d', '{}', `${base}/api/transcript-reader/sync`]);

  axi('open', 'about:blank'); axi('emulate', '--viewport', '480x900x1');
  const url = `${live}?conn=1&watch=1#s=${sid}`;
  const open = (u) => { try { axi('open', u); } catch (e) { /* loading */ } };
  const drawn = async () => { for (let i = 0; i < 120; i += 1) { await sleep(1000); try { if (ev(`return / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0;`)) return true; } catch (e) { /* loading */ } } return false; };
  open(url); await drawn();
  ev(`localStorage.setItem('tr-follow', '0'); return true;`);
  open('about:blank'); open(url);
  check(await drawn(), 'the lite page of a lab conversation is open as a Watch column opens it (?watch=1)');
  await sleep(1500);

  // 1. Before, and after hiding.
  inject(HELPERS);
  const before = state();
  check(before.dockShown && before.blurred === 0 && before.inert === 0 && !before.htmlBlurred, 'before: the message bar is shown and nothing is blurred or inert', JSON.stringify(before));
  axi('screenshot', path.join(shots, 'hidden-send-1-shown.png'));
  const result = run('hideLiteScript');
  await sleep(300);
  const hid = state();
  check(result === 'hidden', 'Conn\'s hideLiteScript runs on the page and answers "hidden"', String(result));
  check(hid.others >= 4 && hid.blurred === hid.others && hid.inert === hid.others && hid.marked === hid.others, 'after: the header, the conversation and every other child of body are blurred and inert', JSON.stringify(hid));
  check(!hid.dockBlurred && !hid.dockInert && hid.dockEvents !== 'none' && hid.dockShown && !hid.htmlBlurred && !hid.bodyInert, 'after: the message bar is sharp, not inert and takes the pointer (the page itself is not blurred, so the bar is not)', JSON.stringify(hid));
  const hit = ev(`return window.__hit();`);
  check(hit.box === 'dock-text' && !hit.mainInside, 'after: a pointer on the box lands on the box, and a pointer on the conversation lands on nothing inside it', JSON.stringify(hit));
  axi('screenshot', path.join(shots, 'hidden-send-2-hidden.png'));

  // 2. A real message, with real pointer events.
  const text = 'Hello from a hidden column, ' + Date.now();
  const calls = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/\n(?=(?:KEYS|PROMPT|TEXT) )/) : [])
    .filter((l) => /^(PROMPT|TEXT) /.test(l)).map((l) => l.replace(/^(PROMPT|TEXT) \S+ \S+ /, '').replace(/\n+$/, ''));
  const had = calls().length;
  const boxUid = uidOf('textbox', 'Message');
  check(Boolean(boxUid), 'the box is in the page\'s accessibility tree (a person and a pointer can reach it)');
  // The page draws itself again after the click (a new snapshot generation): the box is looked up again before it is filled.
  if (boxUid) { await act('textbox', 'Message', 'click'); await sleep(500); await act('textbox', 'Message', 'fill', text); }
  await sleep(500);
  check(ev(`return document.getElementById('dock-text').value;`) === text, 'a real click and typing fill the box of the hidden page', ev(`return document.getElementById('dock-text').value;`));
  axi('screenshot', path.join(shots, 'hidden-send-3-typed.png'));
  const sendUid = uidOf('button', 'Send');
  check(Boolean(sendUid), 'Send is in the accessibility tree and on, now that the box holds a message');
  if (sendUid) await act('button', 'Send', 'click');
  let got = [];
  for (let i = 0; i < 60 && got.length === 0; i += 1) { await sleep(500); got = calls().slice(had); }
  check(got.length === 1 && got[0].includes(text), 'a real click on Send gives the pane the message (the page\'s own send, its Undo window and the server\'s checks)', JSON.stringify(got).slice(0, 200));
  const after = state();
  check(after.blurred === after.others && after.inert === after.others && !after.dockBlurred, 'after the send the page is still hidden: the conversation is blurred and inert, the bar is not', JSON.stringify(after));
  axi('screenshot', path.join(shots, 'hidden-send-4-sent.png'));

  // 3. A child added later is covered; the conversation is still there behind the blur.
  ev(`const d = document.createElement('div'); d.id = 'late-child'; d.textContent = 'a toast'; document.body.appendChild(d); return true;`);
  await sleep(300);
  const late = ev(`return window.__late();`);
  check(late.blurred && late.inert && late.marked, 'a child the page adds while it is hidden is blurred and inert as it appears', JSON.stringify(late));
  check(ev(`return document.getElementById('main').children.length;`) > 0, 'the conversation is still in the page behind the blur');

  // 4. Shown again.
  const shown = run('showScript');
  await sleep(300);
  const back = state();
  const lateBack = ev(`return window.__late();`);
  check(shown === 'shown' && back.blurred === 0 && back.inert === 0 && back.marked === 0 && !back.htmlBlurred && !back.bodyInert && back.mainEvents !== 'none', 'showScript gives every blur, inert and pointer back (and the child added meanwhile)', JSON.stringify({ back, lateBack }));
  check(!lateBack.blurred && !lateBack.inert && !lateBack.marked, 'the child added while hidden is as it was');
  const rehide = run('hideLiteScript'); run('showScript'); run('hideLiteScript'); run('showScript');
  check(rehide === 'hidden' && state().blurred === 0, 'hiding and showing again, twice, leaves the page as it was');

  // 5. A page with no message bar: the whole page.
  open('data:text/html,<body><p id=x>hello</p></body>'); await sleep(1000);
  const bare = run('hideLiteScript');
  const bareState = ev(`return { html: getComputedStyle(document.documentElement).filter.indexOf('blur') >= 0, inert: document.body.inert, events: getComputedStyle(document.documentElement).pointerEvents };`);
  check(bare === 'hidden' && bareState.html && bareState.inert && bareState.events === 'none', 'a page with no #dock gets the whole-page blur, inert and no pointer, as before', JSON.stringify(bareState));
  run('showScript');
  const bareBack = ev(`return { html: getComputedStyle(document.documentElement).filter.indexOf('blur') >= 0, inert: document.body.inert, events: getComputedStyle(document.documentElement).pointerEvents };`);
  check(!bareBack.html && !bareBack.inert && bareBack.events !== 'none', 'and gives it back', JSON.stringify(bareBack));
  finish(stop);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
