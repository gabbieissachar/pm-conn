#!/usr/bin/env node
'use strict';

// Comments on a passage inside an HTML file, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr (nothing is typed into a
// real pane; the owner's server is not touched). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/html-comment-check.js <scratch folder> [screenshots folder] [a large HTML file to copy] [scenes]
//
// scenes is a comma list of `main`, `modes`, `hosted` and `sizes` (default: all). The large file (about 900 KB is a good size) is only read; the run works on a copy. It must hold the words "The first long passage" in a table under the heading "Long table", and "The second long passage" under the heading "Open questions".
//
// What the owner asked (2026-11-25). An HTML file in Documents is a frame with sandbox="allow-scripts"
// and no allow-same-origin, so the page cannot see what is selected in it. The server adds a small script to the end of every HTML page it gives a frame (prototype/htmlframe.js); it
// posts the selected words, the heading above them and their place to the page, which puts "Comment on this" beside them (prototype/htmlselect.js) and builds the same pointer
// and batch as for a markdown file. The run proves, as a person meets it:
//   main   the sandbox is as it was (the file's own probe reaches nothing of the reader); a passage under a heading, Comment on this, Add, a second and a third comment (one with
//          no heading above it), and "Exact text" names the file once with each section and part; the pane is given exactly that; Ctrl+Enter does the same; a message the file
//          forges only fills the box; a link in the file to a page beside it names that page; a selection scrolled out of the frame takes the button away;
//   modes  Desktop width (the frame is scaled), Full screen (no button over the message bar), Expand (the button is above the dialog), the file opened alone (it sees no message),
//          what the server gives the frame (the file's own bytes, then the script), a file whose own policy forbids scripts, and a large real file;
//   hosted the offline copy (sync.py --build-only into the lab's own out/, served by the lab server): its service worker answers the frame, the file's own probe still reaches
//          nothing, and a comment is the same;
//   sizes  the lite page on a 390 px phone with touch and in a 330 px Watch column, and the full page at 1440 px, each in light and dark, with the button, the pointer chip and
//          nothing running off the side or under the message bar.
// The browser cannot drag-select (its drag is an HTML5 drag), so the lab files select a phrase with the Selection API when asked (html-comment-pages.js, LAB_SCRIPT); the mouse
// release and touch long-press paths are covered by htmlselect.test.js only.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');
const { writePages, LAB_SCRIPT } = require('./html-comment-pages');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-html-comment-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const EXAMPLE = process.argv[4] && process.argv[4] !== '-' ? path.resolve(process.argv[4]) : '';
const SCENES = new Set((process.argv[5] || 'main,modes,hosted,sizes').split(','));
const { axi, ev, until, check, startLab, pick, finish, sleep } = make('reader-html-comment-check');

const FILE = '~/lab-docs/plan.html';
const FRAME = `document.querySelector('.htmlframe iframe')`;
const say = (command) => ev(`${FRAME}.contentWindow.postMessage(${JSON.stringify(command)}, '*'); return true;`);
// Everything the frame in view posted to this page since the last call (the page keeps a list of it for the run).
const listen = () => ev(`if (!window.__heard) { window.__heard = []; addEventListener('message', e => { const f = document.querySelector('.htmlframe iframe'); if (f && e.source === f.contentWindow) window.__heard.push(e.data); }); } return true;`);
const hear = () => ev(`const m = window.__heard || []; window.__heard = []; return m;`);
const type = (text) => ev(`const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const press = (id) => ev(`document.getElementById(${JSON.stringify(id)}).click(); return true;`);
const button = (label) => ev(`const b = [...document.querySelectorAll('.btn')].find(x => x.textContent === ${JSON.stringify(label)}); if (!b) return false; b.click(); return true;`);
// A real click on the control with this role and name (the start of it): the snapshot and the click in one go, again when the page drew itself between the two.
const clickReal = (role, name) => {
  for (let attempt = 1; ; attempt++) {
    const line = axi('snapshot').split('\n').find((l) => l.includes(`${role} "${name}`));
    if (!line) throw new Error(`no ${role} "${name}..." in the snapshot`);
    try { axi('click', '@' + line.match(/uid=(\S+)/)[1]); return; } catch (error) { if (attempt >= 4 || !/STALE_REF/.test(error.message)) throw error; }
  }
};
const clickComment = () => clickReal('button', 'Comment on this');
// An expression that waits inside the page (a promise is awaited). Short, because the tool drops long arguments.
function evAsync(expression) {
  if (expression.length > 900) throw new Error(`the expression is ${expression.length} characters long: split it`);
  const line = axi('eval', expression).split('\n').find((l) => l.startsWith('result: '));
  if (!line) throw new Error('no result for: ' + expression);
  let value = JSON.parse(line.slice('result: '.length));
  while (typeof value === 'string') { try { value = JSON.parse(value); } catch (e) { break; } }
  return value;
}

// Waits until the file in the frame has run its lab script (and, for the plan, its sandbox probe): the answer to a ping.
const ready = async (what) => {
  const end = Date.now() + 25000;
  while (Date.now() < end) {
    say({ labCommand: 'ping' }); await sleep(450);
    const pong = hear().find((m) => m.labReply === 'ping');
    if (pong && !/has not run/.test(pong.probe || '')) return pong;
  }
  throw new Error(`timed out waiting for ${what} to answer`);
};
// Asks the file to select this phrase (and to scroll it to the middle of the frame, or leave the frame where it is). Waits for what the frame says about it and for the button.
// { lab: where the file put it, said: what the script said (the last message), n: how many times it said it }
const selectIn = async (find, scroll) => {
  say({ labCommand: 'clear' }); await sleep(450);   // the same words selected again in the same place are not said again, so start from nothing
  hear();
  say({ labCommand: 'select', find, ...(scroll ? { scroll } : {}) });
  let got = [];
  for (let i = 0; i < 30; i++) {
    await sleep(300); got = got.concat(hear());
    if (got.some((m) => m.reader === 'reader-html-selection' && m.text)) break;
  }
  const lab = got.find((m) => m.labReply === 'select');
  if (!lab || !lab.found) throw new Error(`the file has no words "${find}"`);
  const said = got.filter((m) => m.reader === 'reader-html-selection' && m.text);
  if (!said.length) throw new Error(`the frame said nothing about "${find}"`);
  await until(`return { ok: !document.getElementById('float-comment').hidden };`, 'the Comment on this button', 6000);
  return { lab, said: said[said.length - 1], n: said.length };
};
// Where the frame, the button and the window are, in the page's pixels; hit says that the button is what a click at its centre would reach (nothing covers it).
const where = () => ev(`const f = document.querySelector('.htmlframe iframe'), b = document.getElementById('float-comment'), q = x => x.getBoundingClientRect(), r = x => [q(x).left, q(x).top, q(x).right, q(x).bottom].map(n => Math.round(n * 10) / 10), c = q(b), e = document.elementFromPoint((c.left + c.right) / 2, (c.top + c.bottom) / 2);
  const d = document.getElementById('dock'), k = d && getComputedStyle(d).position === 'fixed' ? q(d).top : 0;
  return { frame: r(f), button: r(b), hidden: b.hidden, scale: q(f).width / f.offsetWidth, hit: e === b || b.contains(e), dockTop: Math.round(k), vw: innerWidth, sw: document.documentElement.scrollWidth, label: b.textContent };`);
const near = (a, b, tolerance = 2) => Math.abs(a - b) <= tolerance;
// The button's place for a selection the file reported: under its end (6 px), starting at its left edge, inside the frame.
const expectBelow = (w, rect) => {
  const left = w.frame[0] + rect[0] * w.scale, bottom = w.frame[1] + rect[3] * w.scale;
  return near(w.button[1], bottom + 6) && near(w.button[0], Math.max(left, w.frame[0]), 2.5) && w.button[3] <= w.frame[3] && w.button[2] <= w.vw;
};
const dockState = () => ev(`const q = i => document.getElementById(i); return { chip: q('dock-chip').hidden ? '' : q('dock-chip-title').textContent.trim(), passage: q('dock-passage').hidden ? '' : q('dock-passage-text').textContent.trim(), text: q('dock-text').value };`);
const BATCH = `const q = i => document.getElementById(i);
  return { items: [...document.querySelectorAll('#dock-batch-list li:not(.group)')].map(li => li.innerText.replace(/\\s+/g, ' ').trim()), groups: [...document.querySelectorAll('#dock-batch-list li.group')].map(li => li.innerText.trim()), exact: q('dock-preview-text').textContent };`;
const exactText = async () => {
  ev(`const t = document.getElementById('dock-preview-toggle'); if (document.getElementById('dock-preview').hidden) t.click(); return true;`); await sleep(300);
  return ev(BATCH);
};
const batchGone = () => ev(`return document.getElementById('dock-batch').hidden;`);
const count = (text, re) => (text.match(re) || []).length;
const show = (tag, s) => process.stdout.write(`      ${tag}: batch list ${JSON.stringify(s.groups)} ${JSON.stringify(s.items)}\n      ${tag}: exact text:\n${s.exact.split('\n').map((l) => '        | ' + l).join('\n')}\n`);
// A comment as a person writes it: the words are selected in the frame, Comment on this is clicked (really), the words are typed and Add is pressed.
const commentOn = async (find, words, scroll) => {
  const s = await selectIn(find, scroll);
  clickComment(); await sleep(300);
  type(words); await sleep(150); press('dock-add'); await sleep(300);
  return s;
};
const shot = (name) => axi('screenshot', path.join(shots, name));
// One call sets the size and the colours (a second emulate call alone puts the other back to the browser's own).
const screen = { viewport: '1440x900x1', mode: 'light' };
const emulate = (viewport = screen.viewport, mode = screen.mode) => { screen.viewport = viewport; screen.mode = mode; axi('emulate', '--viewport', viewport, '--color-scheme', mode); };

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const pages = path.join(folder, 'pages');
  const files = writePages(pages);
  // The large file is only read: the lab gets a copy that has the lab's selecting script added (the original is not touched).
  let big = '', bigName = '';
  if (EXAMPLE) {
    bigName = path.basename(EXAMPLE);
    big = path.join(pages, bigName);
    const original = fs.readFileSync(EXAMPLE);
    fs.writeFileSync(big, Buffer.concat([original, Buffer.from('\n' + LAB_SCRIPT, 'utf8')]));
    files.push(big);
  }
  process.env.LAB_DOCS = '2';
  process.env.LAB_HTML_PAGES = files.join(path.delimiter);
  const { lab, page, port, stop } = await startLab(folder);
  const liteBase = `http://localhost:${port}/setup/transcript-reader/out/live/index.html`;
  const sid = lab.crew[0];
  // The page on screen at this size, on the conversation that names the files: the full page, or the lite page of its own (what a Watch column or the phone loads).
  const openAt = async (kind, viewport, mode = 'light') => {
    if (kind === 'full') { axi('open', 'about:blank'); emulate(viewport, mode); axi('open', page); await sleep(1500); ev(`localStorage.setItem('tr-follow', '0'); return true;`); axi('open', 'about:blank'); axi('open', page); await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main').children.length > 0 };`, 'the page'); pick('crew-1'); await sleep(900); return; }
    axi('open', 'about:blank'); emulate(viewport, mode);
    axi('open', `${liteBase}${kind === 'watch' ? '?conn=1&watch=1' : ''}#s=${sid}`); await sleep(2500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    await until(`return { ok: document.getElementById('dock') && !document.getElementById('dock').hidden };`, 'the lite page message box', 30000);
    await sleep(800);
  };
  // Documents, then the row of this file (a phone has the list on a page of its own, so the row is how the file is reached), then the frame answering the lab's ping.
  const openDoc = async (name) => {
    ev(`const t = document.getElementById('tab-doc'); (t.offsetParent ? t : document.getElementById('view-doc')).click(); return true;`); await sleep(900);
    ev(`const g = document.querySelector('.ghead'); if (g && g.getAttribute('aria-expanded') !== 'true') g.click(); return true;`); await sleep(300);
    await until(`const r = [...document.querySelectorAll('.frow')].find(x => x.title.endsWith('/${name}')); if (!r) return { ok: false }; r.click(); return { ok: true };`, `the row of ${name}`);
    await until(`return { ok: Boolean(document.querySelector('.htmlframe iframe')) };`, `the frame of ${name}`);
    listen();
    return ready(name);
  };
  // A record of the fake Herdr's log is one call: its first line starts with the word, and a message of several lines runs on until the next record.
  const calls = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/\n(?=(?:KEYS|PROMPT|TEXT) )/) : [])
    .filter((l) => /^(PROMPT|TEXT) /.test(l)).map((l) => l.replace(/^(PROMPT|TEXT) \S+ \S+ /, '').replace(/\n+$/, ''));
  const send = async (tag) => {
    const before = calls().length;
    press('dock-send'); await sleep(300);
    press('dock-add');
    // The fake pane clears its input a few times before it is typed into, which takes a while on a busy machine: up to 40 seconds.
    for (let i = 0; i < 160 && calls().length === before; i++) await sleep(250);
    const got = calls().slice(before);
    for (let i = 0; i < 160 && !batchGone(); i++) await sleep(250);
    process.stdout.write(`      ${tag}: the pane was given ${JSON.stringify(got)}\n`);
    if (!got.length) process.stdout.write(`      ${tag}: the bar says ${JSON.stringify(ev(`const q = i => document.getElementById(i); return { status: q('dock-status').textContent, send: q('dock-send').textContent, add: q('dock-add').textContent, sendOff: q('dock-send').disabled };`))}\n`);
    return got;
  };
  // Clear all asks first ("Remove all N?"), and the second press does it; a batch kept from an earlier scene is gone before the next starts.
  const clearBatch = async () => {
    if (batchGone()) return;
    press('dock-batch-clear'); await sleep(250); press('dock-batch-clear'); await sleep(400);
  };
  // Leaves the box and the batch as they were found, so the next scene starts clean.
  const clean = async () => {
    ev(`const c = document.getElementById('dock-chip-drop'); if (c && !document.getElementById('dock-chip').hidden) c.click(); const t = document.getElementById('dock-text'); t.value = ''; t.dispatchEvent(new Event('input', { bubbles: true })); return true;`); await sleep(300);
  };
  const P1 = 'Which corner shows the Bookmark list first?', P2 = 'The reading notes block stays as drawn.', P3 = 'An intro that comes before any heading';
  try {
    if (SCENES.has('main')) {
      process.stdout.write('--- main: the full page, 1440 px, light\n');
      await openAt('full', '1440x900x1', 'light');
      const probe = await openDoc('plan.html');
      const sandbox = ev(`return ${FRAME}.getAttribute('sandbox');`);
      check(sandbox === 'allow-scripts', 'the frame is still sandboxed with allow-scripts and no allow-same-origin', String(sandbox));
      const refused = ['parent.document', 'parent.location.href', 'localStorage', 'document.cookie', 'fetch'].every((k) => new RegExp(`${k.replace('.', '\\.')}: refused`).test(probe.probe));
      check(refused && /origin: reached null/.test(probe.probe), "the file's own script still reaches nothing of the reader (its origin is null; the page, its storage, cookies and API are refused)", probe.probe.replace(/\n/g, ' | '));

      // 1. a passage under a heading: the button appears under it, in the frame, and nothing covers it
      let s = await selectIn(P1);
      let w = where();
      check(s.said.section === 'Open questions' && s.said.text === P1, 'the frame names the words and the heading above them', JSON.stringify({ text: s.said.text, section: s.said.section }));
      check(expectBelow(w, s.lab.rect) && w.hit && !w.hidden, 'Comment on this is under the selected words, inside the frame, with nothing over it', JSON.stringify({ rect: s.lab.rect, w }));
      shot('main-1-button-1440-light.png');
      clickComment(); await sleep(400);
      let d = dockState();
      check(/Comment on plan\.html to crew-1/.test(d.chip) && d.passage.includes(P1), 'a real click on it puts the pointer on the message bar: the file, and the passage', JSON.stringify(d));
      check(ev(`return document.getElementById('float-comment').hidden;`), 'the button is gone once the comment is begun');
      type('which corner is first?'); await sleep(150); press('dock-add'); await sleep(300);
      // 2. a second comment under another heading, 3. a third with no heading above it
      await commentOn(P2, 'keep the picture dropped');
      s = await selectIn(P3);
      check(s.said.section === '', 'a passage with no heading above it has no section', JSON.stringify(s.said.section));
      clickComment(); await sleep(300); type('this opening could go'); await sleep(150); press('dock-add'); await sleep(300);
      ev(`document.getElementById('dock-batch-toggle').click(); return true;`); await sleep(200);
      const text = await exactText();
      show('three comments on one HTML file', text);
      shot('main-2-exact-text-1440-light.png');
      const first = text.exact.split('\n')[0];
      check(first === `Re the file ${FILE}, 3 comments:` && count(text.exact, /Re the file/g) === 1, '"Exact text" names the file once, with the count', first);
      check(new RegExp(`\\n1\\. Section "Open questions", the part "${P1.replace(/[?.]/g, '\\$&')}": which corner is first\\?\\n`).test(text.exact) && /\n2\. Section "Decisions", the part "The reading notes block stays as drawn\."[^\n]*: keep the picture dropped\n/.test(text.exact), 'each comment keeps its section and the words it is about', text.exact);
      check(/\n3\. The part "An intro that comes before any heading": this opening could go$/.test(text.exact), 'the comment with no heading above it has the part and no section', text.exact);
      check(text.items.length === 3 && text.groups.length === 1 && text.groups[0] === `Re the file ${FILE}` && text.items.every((i) => !/lab-docs/.test(i)), 'the batch list names the file once, above the comments', JSON.stringify(text));
      const got = await send('main');
      check(got.length === 1 && got[0] === text.exact, 'the pane was given exactly what "Exact text" showed, in one message', JSON.stringify(got));

      // a heading that is not drawn is passed over for the one above it
      s = await selectIn('A paragraph under a heading that is not drawn');
      check(s.said.section === 'Open questions', 'a heading that is not drawn is passed over for the one above it', s.said.section);

      // 4. Ctrl+Enter: a real click in the frame (focus), the words selected, the key pressed: the same pointer, no button needed
      await clean();
      clickReal('heading', 'Plan for the search page'); await sleep(400);   // a real click in the frame gives it the keyboard
      hear();
      s = await selectIn(P2);
      axi('press', 'Control+Enter'); await sleep(700);
      d = dockState();
      check(/Comment on plan\.html to crew-1/.test(d.chip) && d.passage.includes(P2), 'Ctrl+Enter with words selected in the frame begins the same comment', JSON.stringify(d));
      await clean();

      // 5. a message the file writes itself fills the box and nothing more
      const before = calls().length;
      hear();
      clickReal('button', 'Forge a comment'); await sleep(600);
      w = where();
      check(!w.hidden, 'a forged message shows the button too: the file can say anything it likes about its own selection', JSON.stringify(w.button));
      clickComment(); await sleep(400);
      d = dockState();
      check(/Comment on plan\.html to crew-1/.test(d.chip) && d.passage.includes('FORGED words the file wrote itself') && d.text === '', 'clicking it only puts the forged words in the box', JSON.stringify(d));
      await sleep(800);
      check(calls().length === before, 'nothing was sent to the pane: only Send does that', JSON.stringify(calls().slice(before)));
      await clean();

      // 6. a link in the file to a page beside it: the comment names that page
      clickReal('link', 'A second page beside this one'); await sleep(900);
      await ready('second.html');
      s = await selectIn('Words on the second page');
      check(s.said.page.endsWith('/second.html'), 'the frame says which page it shows', s.said.page);
      clickComment(); await sleep(400);
      d = dockState();
      check(/Comment on second\.html to crew-1/.test(d.chip), 'the comment is about the page the frame shows', JSON.stringify(d));
      type('this page is fine'); await sleep(150);
      const line = (await exactText()).exact;
      check(line === 'Re the file ~/lab-docs/second.html, section "The second page", the part "Words on the second page": this page is fine', 'its pointer names that page, below the folder of the file that was opened', line);
      await clean();
      // the words of the page that went are gone: no button for them
      check(ev(`return document.getElementById('float-comment').hidden;`), 'no button is left over from the page the link led away from');
      button('Reload'); await sleep(1200);
      await ready('plan.html again');

      // 7. a selection scrolled out of the frame takes the button away, and scrolling back brings it back
      s = await selectIn('The last paragraph, far below the first screen', 'center');
      w = where();
      check(expectBelow(w, s.lab.rect) || w.button[3] <= w.frame[3], 'a selection scrolled into view has its button inside the frame', JSON.stringify({ rect: s.lab.rect, w }));
      shot('main-3-scrolled-1440-light.png');
      hear(); say({ labCommand: 'scroll', y: 0 }); await sleep(900);
      check(ev(`return document.getElementById('float-comment').hidden;`), 'scrolled out of view, the selection has no button');
      say({ labCommand: 'scroll', y: 100000 }); await sleep(900);
      check(!ev(`return document.getElementById('float-comment').hidden;`), 'scrolled back, the button comes back with it');
      await clean();
    }

    if (SCENES.has('modes')) {
      process.stdout.write('--- modes\n');
      await openAt('full', '1440x900x1', 'light');
      await openDoc('plan.html');
      // Desktop width: the page is laid out 1280 px wide and shrunk, so the selection's place is scaled
      button('Desktop width'); await sleep(900); await ready('plan.html at desktop width');
      let s = await selectIn(P1);
      let w = where();
      check(w.scale < 0.95 && expectBelow(w, s.lab.rect) && w.hit, 'Desktop width: the button follows the scaled words', JSON.stringify({ rect: s.lab.rect, w }));
      shot('modes-desktop-width-1440-light.png');
      button('Desktop width'); await sleep(900);
      // Full screen: the frame covers the message bar, so there is nothing to comment into
      s = await selectIn(P1);
      button('Full screen'); await sleep(1000);
      check(ev(`return document.getElementById('float-comment').hidden;`), 'Full screen: no button over the message bar');
      hear(); say({ labCommand: 'select', find: P2 }); await sleep(900);
      check(ev(`return document.getElementById('float-comment').hidden;`), 'Full screen: a new selection offers none either');
      shot('modes-full-screen-1440-light.png');
      button('Exit'); await sleep(1000);
      check(!ev(`return document.getElementById('float-comment').hidden;`), 'Exit brings the button back for the words still selected');
      // Expand: the file in a dialog; the button is above it and works
      await clean(); button('Expand'); await sleep(1000); await ready('plan.html in the dialog');
      s = await selectIn(P1);
      w = where();
      check(w.hit && !w.hidden && expectBelow(w, s.lab.rect), 'Expand: the button is above the dialog and under the words', JSON.stringify({ rect: s.lab.rect, w }));
      shot('modes-expand-1440-light.png');
      clickComment(); await sleep(400);
      let d = dockState();
      check(/Comment on plan\.html to crew-1/.test(d.chip) && d.passage.includes(P1), 'Expand: the comment goes to the message bar under the dialog', JSON.stringify(d));
      await clean();
      ev(`document.querySelector('.dlg-close').click(); return true;`); await sleep(600);

      // what the server gives the frame: the file's own bytes first, then the script (and an asset is not changed)
      const url = ev(`return ${FRAME}.src;`);
      const served = evAsync(`(async()=>{const t=await (await fetch(${JSON.stringify(url)})).text();return {len:t.length,tail:t.slice(-40),tails:t.lastIndexOf('\\n<script>')}})()`);
      const plan = fs.readFileSync(path.join(pages, 'plan.html'), 'utf8');
      check(served.len > plan.length && served.tail.endsWith('</script>\n') && served.tails >= plan.length, "the server gives the frame the file's own text, then the reader's script", JSON.stringify(served));

      // alone in a tab there is no reader page to tell: the script does nothing and the file sees no message
      const alone = ev(`return document.querySelector('.htmlbar a.btn').href;`);
      axi('newpage', alone); await sleep(1500);
      ev(`const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT); let n; while ((n = w.nextNode())) { const i = n.data.indexOf('Which corner'); if (i >= 0) { const r = document.createRange(); r.setStart(n, i); r.setEnd(n, i + 20); const s = getSelection(); s.removeAllRanges(); s.addRange(r); break; } } return true;`);
      await sleep(900);
      const lone = ev(`return { top: window.parent === window, selected: getSelection().toString(), heard: window.labSelf };`);
      check(lone.top && lone.selected.startsWith('Which corner') && lone.heard === 0, 'Open alone: the file is the top page, has a selection, and no reader-html-selection message ever reached it', JSON.stringify(lone));
      shot('modes-open-alone-1440-light.png');
      try { const pages2 = axi('pages'); const ids = [...pages2.matchAll(/(\d+):/g)].map((m) => m[1]); if (ids.length > 1) { axi('closepage', ids[ids.length - 1]); } } catch (e) { /* the next scene opens its own page */ }

      // a file whose own policy forbids scripts has no reader script: it keeps "Message about this file" and nothing breaks
      await openAt('full', '1440x900x1', 'light');
      ev(`const t = document.getElementById('tab-doc'); (t.offsetParent ? t : document.getElementById('view-doc')).click(); return true;`); await sleep(900);
      await until(`const r = [...document.querySelectorAll('.frow')].find(x => x.title.endsWith('/strict.html')); if (!r) return { ok: false }; r.click(); return { ok: true };`, 'the row of strict.html');
      await until(`return { ok: Boolean(document.querySelector('.htmlframe iframe')) };`, 'the frame of strict.html');
      await sleep(1200);
      check(ev(`return document.getElementById('float-comment').hidden && [...document.querySelectorAll('.btn')].some(x => x.textContent === 'Message about this file');`), 'a file with its own no-script policy still opens, with Message about this file and no button');
      shot('modes-strict-policy-1440-light.png');

      if (big) {
        // the large real file: the same, on 900 KB
        await openAt('full', '1440x900x1', 'light');
        await openDoc(bigName);
        const url2 = ev(`return ${FRAME}.src;`);
        const sizes = evAsync(`(async()=>{const t=await (await fetch(${JSON.stringify(url2)})).text();return {len:t.length,end:t.slice(-30)}})()`);
        const orig = fs.readFileSync(big, 'utf8');
        check(sizes.len > orig.length && sizes.end.endsWith('</script>\n'), 'the large file arrives whole, its own bytes first and the reader\'s script after them', JSON.stringify({ served: sizes.len, file: orig.length }));
        let b1 = await selectIn('The first long passage', 'center');
        check(b1.said.section === 'Long table', 'the large file: the nearest heading above a passage in a table cell', b1.said.section);
        shot('modes-large-file-1440-light.png');
        // the snapshot of a 900 KB page is cut short before the button, so here the button is pressed from the page (the others in this run are real clicks)
        press('float-comment'); await sleep(400); type('why only then?'); await sleep(150); press('dock-add'); await sleep(300);
        b1 = await selectIn('The second long passage', 'center');
        check(b1.said.section === 'Open questions', 'the large file: a passage in the first Open questions list', b1.said.section);
        press('float-comment'); await sleep(400); type('agreed'); await sleep(150); press('dock-add'); await sleep(300);
        ev(`document.getElementById('dock-batch-toggle').click(); return true;`); await sleep(200);
        const t2 = await exactText();
        show('the large file', t2);
        check(t2.exact.split('\n')[0] === `Re the file ~/lab-docs/${bigName}, 2 comments:` && count(t2.exact, /Re the file/g) === 1 && /Section "Long table"/.test(t2.exact) && /Section "Open questions"/.test(t2.exact), 'the large file: "Exact text" names it once with both headings', t2.exact);
        const got2 = await send('large file');
        check(got2.length === 1 && got2[0] === t2.exact, 'the large file: the pane was given exactly that', JSON.stringify(got2).slice(0, 300));
        const after = fs.readFileSync(EXAMPLE);
        check(Buffer.compare(after.subarray(0, 100), fs.readFileSync(big).subarray(0, 100)) === 0, 'the original of the large file was only read (the copy carries the lab script)');
      }
    }

    if (SCENES.has('hosted')) {
      process.stdout.write('--- hosted: the offline copy, built in the lab and opened at localhost\n');
      // The lab's own copy of the repo builds its own out/hosted (the owner's reader, on its own port, is never asked).
      execFileSync('python3', [path.join(lab.repo, 'setup', 'transcript-reader', 'sync.py'), '--build-only', '--reading-list', '--no-workspace'],
        { encoding: 'utf8', timeout: 240000, env: { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH } });
      axi('open', 'about:blank'); emulate('1440x900x1', 'light');
      axi('open', `http://localhost:${port}/setup/transcript-reader/out/hosted/index.html#s=${sid}`); await sleep(3000);
      ev(`localStorage.setItem('tr-follow', '0'); return true;`);
      await until(`return { ok: Boolean(document.getElementById('tab-doc')) && Boolean(navigator.serviceWorker.controller) };`, 'the hosted page and its worker', 30000);
      const probe = await openDoc('plan.html');
      check(/parent\.document: refused/.test(probe.probe) && /localStorage: refused/.test(probe.probe) && /origin: reached null/.test(probe.probe), "hosted: the file's own script still reaches nothing of the page (the worker's policy sandboxes it)", probe.probe.replace(/\n/g, ' | '));
      const s = await selectIn(P1);
      const w = where();
      check(s.said.section === 'Open questions' && expectBelow(w, s.lab.rect) && w.hit, 'hosted: the button is under the words', JSON.stringify({ said: s.said.section, w }));
      shot('hosted-1-button-1440-light.png');
      clickComment(); await sleep(400);
      type('from the offline copy'); await sleep(150);
      const line = (await exactText()).exact;
      check(line === `Re the file ${FILE}, section "Open questions", the part "${P1}": from the offline copy`, 'hosted: the comment has the same pointer', line);
      await clean();
    }

    if (SCENES.has('sizes')) {
      const sizes = [
        { name: '1440', kind: 'full', viewport: '1440x900x1' },
        { name: '390-touch', kind: 'lite', viewport: '390x844x2,mobile,touch' },
        { name: '330-watch', kind: 'watch', viewport: '330x800x2' },
      ];
      for (const size of sizes) {
        for (const mode of ['light', 'dark']) {
          const tag = `${size.name} ${mode}`;
          process.stdout.write(`--- sizes: ${tag}\n`);
          await openAt(size.kind, size.viewport, mode); await sleep(500);
          await openDoc('plan.html');
          await clearBatch(); await clean();
          const s = await selectIn(P1);
          const w = where();
          check(expectBelow(w, s.lab.rect) && w.hit && !w.hidden, `${tag}: the button is under the words, inside the frame, with nothing over it`, JSON.stringify({ rect: s.lab.rect, w }));
          check(w.sw <= w.vw, `${tag}: nothing runs off the side`, JSON.stringify({ sw: w.sw, vw: w.vw }));
          check(!w.dockTop || w.button[3] <= w.dockTop, `${tag}: the button is not under the fixed message bar`, JSON.stringify({ button: w.button, dockTop: w.dockTop }));
          shot(`sizes-${size.name}-${mode}-1-button.png`);
          clickComment(); await sleep(500);
          const d = dockState();
          check(/Comment on plan\.html to crew-1/.test(d.chip) && d.passage.includes(P1), `${tag}: the pointer is on the message bar`, JSON.stringify(d));
          shot(`sizes-${size.name}-${mode}-2-pointer.png`);
          type(`a comment at ${size.name}`); await sleep(150); press('dock-add'); await sleep(300);
          await selectIn(P2, 'center');   // in a 330 px column this paragraph is below the first screen of the frame
          clickComment(); await sleep(400);
          type('and a second one'); await sleep(150); press('dock-add'); await sleep(300);
          ev(`const t = document.getElementById('dock-batch-toggle'); if (document.getElementById('dock-batch-list').hidden) t.click(); return true;`); await sleep(200);
          const t = await exactText();
          check(t.exact.split('\n')[0] === `Re the file ${FILE}, 2 comments:` && count(t.exact, /Re the file/g) === 1 && /Section "Open questions"/.test(t.exact) && /Section "Decisions"/.test(t.exact), `${tag}: "Exact text" names the file once with both sections`, t.exact);
          shot(`sizes-${size.name}-${mode}-3-batch.png`);
          const col = ev(`return { sw: document.documentElement.scrollWidth, iw: innerWidth };`);
          check(col.sw <= col.iw, `${tag}: with the batch open, nothing runs off the side`, JSON.stringify(col));
          // Send is not pressed: the batch is thrown away with the page's own Clear all (two presses), so the next size starts empty
          await clearBatch();
          check(batchGone(), `${tag}: Clear all empties the batch`);
        }
      }
    }
  } catch (error) {
    check(false, 'the run finished', error.message);
  } finally {
    finish(stop);
  }
})();
