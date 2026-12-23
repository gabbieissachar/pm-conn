#!/usr/bin/env node
'use strict';

// Several comments on a document, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr
// (nothing is typed into a real pane; the owner's server is not touched). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-batch-check.js <scratch folder> [screenshots folder] [lite]
//
// With `lite` it runs on the lite page (what a Watch column shows) instead of the full page, and looks at the kept batch in a 330 px column too.
//
// What the owner met: with a few comments added to a batch on one file, "Re the file <path>, section ..." was in front of every comment, in the
// batch list, in "Exact text" and in what the pane was given. The file is named once now. The run builds the lab with markdown files
// (pane_lab.py, LAB_DOCS) and looks at the batch list, "Exact text" and the text the fake Herdr recorded for the pane for:
//   1. three comments on one file (two passages and the whole file), then a reload (the batch is kept as written and the message is built when
//      it is sent), then Send;
//   2. two comments on one file and one on another;
//   3. a comment on a reply, then two on a file (the reply keeps its own pointer);
//   4. one comment on a file (unchanged), and one in the box with one in the batch (the preview counts what is in the box).
// It prints what it saw, so the same run on the old page is the reproduction.

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-batch-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const LITE = process.argv[4] === 'lite';
const { axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-batch-check');

const type = (text) => ev(`const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const press = (id) => ev(`document.getElementById(${JSON.stringify(id)}).click(); return true;`);
const waitButton = () => until(`const f = document.getElementById('float-comment'); return { ok: !f.hidden };`, 'the Comment on this button');
// Select words inside the first paragraph under the nth "## Part" heading of the file on screen, as a mouse would.
const selectInPart = async (part) => {
  ev(`const h = [...document.querySelectorAll('.doc-body h2')][${part - 1}]; let p = h.nextElementSibling; while (p && p.tagName !== 'P') p = p.nextElementSibling;
    const n = document.createTreeWalker(p, NodeFilter.SHOW_TEXT).nextNode(); const r = document.createRange(); r.setStart(n, 2); r.setEnd(n, 34);
    const s = getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); return true;`);
  await waitButton();
};
// Select words in the first reply card of the conversation.
const selectInReply = async () => {
  ev(`const p = document.querySelector('.reply .md p'); const n = document.createTreeWalker(p, NodeFilter.SHOW_TEXT).nextNode(); const r = document.createRange(); r.setStart(n, 0); r.setEnd(n, 8);
    const s = getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); return true;`);
  await waitButton();
};
const add = async (words) => { type(words); await sleep(150); press('dock-add'); await sleep(300); };
const commentOnPart = async (part, words) => { await selectInPart(part); press('float-comment'); await sleep(250); await add(words); };
const commentOnReply = async (words) => { await selectInReply(); press('float-comment'); await sleep(250); await add(words); };
const commentOnFile = async (words) => {
  ev(`getSelection().removeAllRanges(); const b = [...document.querySelectorAll('.btn')].find(x => x.textContent === 'Message about this file'); b.click(); return true;`); await sleep(250);
  await add(words);
};
const openNotes = async (n) => {
  await until(`const rows = [...document.querySelectorAll('.frow')]; return { ok: rows.length > 0 };`, 'the file list');
  ev(`const r = [...document.querySelectorAll('.frow')].find(x => x.title.endsWith('notes-${n}.md')); if (!r) return { ok: false }; r.click(); return { ok: true };`);
  await sleep(900);
  await until(`return { ok: document.querySelector('.doc-body h1') && document.querySelector('.doc-body h1').textContent === 'Notes ${n}' };`, `notes-${n}.md open`);
};
const view = async (id) => { ev(`document.getElementById(${JSON.stringify(id)}).click(); return true;`); await sleep(900); };
const BATCH = `const q = i => document.getElementById(i);
  return { items: [...document.querySelectorAll('#dock-batch-list li:not(.group)')].map(li => li.innerText.replace(/\\s+/g, ' ').trim()), groups: [...document.querySelectorAll('#dock-batch-list li.group')].map(li => li.innerText.trim()),
    send: q('dock-send').textContent, exact: q('dock-preview-text').textContent };`;
// An emptied batch hides its box and leaves the old rows in it, so ask the box.
const batchGone = () => ev(`return document.getElementById('dock-batch').hidden;`);
const exactText = async () => {
  ev(`const t = document.getElementById('dock-preview-toggle'); if (document.getElementById('dock-preview').hidden) t.click(); return true;`); await sleep(300);
  return ev(BATCH);
};
const count = (text, re) => (text.match(re) || []).length;
const show = (tag, s) => process.stdout.write(`      ${tag}: batch list ${JSON.stringify(s.groups)} ${JSON.stringify(s.items)}\n      ${tag}: exact text:\n${s.exact.split('\n').map((l) => '        | ' + l).join('\n')}\n`);

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  process.env.LAB_DOCS = '3';
  const { lab, page, port, stop } = await startLab(folder);
  const liteUrl = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`;  // crew-1's conversation, the one with the files
  // The page on screen at this size, on the crew-1 conversation: the full page, or the lite page of its own (no picker).
  const openAt = async (viewport) => {
    if (!LITE) { await openPage(page, viewport); pick('crew-1'); await sleep(900); return; }
    axi('open', 'about:blank'); axi('emulate', '--viewport', viewport); axi('open', liteUrl); await sleep(2500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    await until(`return { ok: document.getElementById('dock') && !document.getElementById('dock').hidden };`, 'the lite page message box', 30000);
    await sleep(800);
  };
  // A record of the fake Herdr's log is one call: its first line starts with the word, and a message of several lines runs on until the next record.
  const calls = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/\n(?=(?:KEYS|PROMPT|TEXT) )/) : [])
    .filter((l) => /^(PROMPT|TEXT) /.test(l)).map((l) => l.replace(/^(PROMPT|TEXT) \S+ \S+ /, '').replace(/\n+$/, ''));
  // Send the batch: Send holds it for the Undo window, "Now" sends at once; wait for the pane to be given it and the batch to be gone.
  const send = async (tag) => {
    const before = calls().length;
    press('dock-send'); await sleep(300);
    press('dock-add');
    for (let i = 0; i < 40 && calls().length === before; i++) await sleep(250);
    const got = calls().slice(before);
    for (let i = 0; i < 40 && !batchGone(); i++) await sleep(250);
    process.stdout.write(`      ${tag}: the pane was given ${JSON.stringify(got)}\n`);
    return got;
  };
  const FILE = '~/lab-docs/notes-2.md';
  try {
    await openAt('1440x900x1');
    await view('tab-doc');
    await openNotes(2);

    // ---- 1. three comments on one file: two on passages, one on the whole file
    await commentOnPart(1, 'move this earlier');
    await commentOnPart(3, 'which vendor is this?');
    await commentOnFile('the whole file reads well');
    ev(`document.getElementById('dock-batch-toggle').click(); return true;`); await sleep(200);
    let s = await exactText();
    show('1 three comments, one file', s);
    axi('screenshot', path.join(shots, '1-three-comments-one-file.png'));
    check(s.exact.split('\n')[0] === `Re the file ${FILE}, 3 comments:`, '1: the first line names the file and the count', s.exact.split('\n')[0]);
    check(count(s.exact, /Re the file/g) === 1, '1: the file is named once in the whole message', String(count(s.exact, /Re the file/g)));
    check(/\n1\. Section "Part 1 of notes 2", the part "[^"]+": move this earlier\n/.test(s.exact) && /\n2\. Section "Part 3 of notes 2", the part "[^"]+": which vendor is this\?\n/.test(s.exact), '1: each comment keeps its section and the words it is about', s.exact);
    check(/\n3\. The file as a whole: the whole file reads well$/.test(s.exact), '1: a comment on the whole file says so', s.exact);
    check(s.items.length === 3 && s.items.every((i) => !/Re the file|lab-docs/.test(i)) && s.groups.length === 1 && s.groups[0] === `Re the file ${FILE}`, '1: the batch list names the file once, on a line above the comments', JSON.stringify(s));
    // a reload: the batch is kept as written, the message is built when it is sent
    await openAt('1440x900x1');
    s = await exactText();
    check(ev(`return document.getElementById('dock-chip').hidden && document.getElementById('dock-text').value === '';`), '1: after a reload the box is empty, with no pointer chip left over from the last comment added');
    check(s.items.length === 3 && s.exact.split('\n')[0] === `Re the file ${FILE}, 3 comments:` && count(s.exact, /Re the file/g) === 1, '1: after a reload the kept batch reads the same', s.exact.split('\n')[0]);
    const text1 = s.exact;
    if (LITE) {
      // a Watch column is 330 px wide: the batch list and the message in it, nothing running off the side
      await openAt('330x800x1');
      ev(`const t = document.getElementById('dock-batch-toggle'); if (document.getElementById('dock-batch-list').hidden) t.click(); return true;`); await sleep(300);
      s = await exactText();
      const col = ev(`return { sw: document.documentElement.scrollWidth, iw: innerWidth, group: [...document.querySelectorAll('#dock-batch-list li.group')].map(li => { const r = li.getBoundingClientRect(); return [Math.round(r.left), Math.round(r.right)]; }) };`);
      check(col.sw <= col.iw && col.group.length === 1 && col.group[0][1] <= col.iw, 'a 330 px column: the batch list shows the file once, and nothing runs off the side', JSON.stringify(col));
      check(s.exact === text1, 'a 330 px column: the kept batch reads the same', s.exact.split('\n')[0]);
      axi('screenshot', path.join(shots, '1b-lite-330.png'));
      await openAt('1440x900x1');
    }
    let got = await send('1');
    check(got.length === 1 && got[0] === text1, '1: the pane was given exactly what "Exact text" showed, in one message', JSON.stringify(got));
    check(batchGone(), '1: the batch is gone after the send');

    // ---- 2. two comments on one file, one on another
    await view('tab-doc');
    await openNotes(2);
    await commentOnPart(1, 'tighten this');
    await commentOnPart(2, 'cite a source');
    await openNotes(3);
    await commentOnPart(4, 'and this one is on the other file');
    ev(`document.getElementById('dock-batch-toggle').click(); return true;`); await sleep(200);
    s = await exactText();
    show('2 two files', s);
    axi('screenshot', path.join(shots, '2-two-files.png'));
    const lines2 = s.exact.split('\n');
    check(lines2[0] === '3 comments:' && lines2[2] === `Re the file ${FILE}, comments 1 to 2:`, '2: two on the first file get one line of their own, the count line stays', s.exact);
    check(count(s.exact, /Re the file ~\/lab-docs\/notes-2\.md/g) === 1 && count(s.exact, /Re the file ~\/lab-docs\/notes-3\.md, section "Part 4 of notes 3"/g) === 1, '2: each file is named once; the lone comment on the other file keeps its pointer', s.exact);
    check(s.groups.length === 1 && s.items.length === 3 && /notes-3\.md, section "Part 4 of notes 3"/.test(s.items[2]), '2: the batch list groups the two and shows the third as it was', JSON.stringify(s));
    got = await send('2');
    check(got.length === 1 && got[0] === s.exact, '2: the pane was given exactly what "Exact text" showed', JSON.stringify(got));

    // ---- 3. a comment on a reply, then two on a file
    await view('tab-reader');
    await commentOnReply('this reply first');
    await view('tab-doc');
    await openNotes(2);
    await commentOnPart(5, 'second, on the file');
    await commentOnPart(6, 'third, on the file');
    ev(`document.getElementById('dock-batch-toggle').click(); return true;`); await sleep(200);
    s = await exactText();
    show('3 a reply then a file', s);
    const lines3 = s.exact.split('\n');
    check(lines3[0] === '3 comments:' && /^1\. Re your reply/.test(lines3[2]) && lines3[4] === `Re the file ${FILE}, comments 2 to 3:`, '3: the reply keeps its pointer; the two on the file share one line', s.exact);
    got = await send('3');
    check(got.length === 1 && got[0] === s.exact, '3: the pane was given exactly what "Exact text" showed', JSON.stringify(got));

    // ---- 4. one comment on a file as before, then one in the batch and one in the box
    await commentOnPart(1, 'only one');
    s = await exactText();
    show('4 one comment', s);
    check(/^Re the file ~\/lab-docs\/notes-2\.md, section "Part 1 of notes 2", the part "[^"]+": only one$/.test(s.exact), '4: one comment is a plain message with its own pointer (no count line)', s.exact);
    await selectInPart(2); press('float-comment'); await sleep(250); type('and one still in the box'); await sleep(300);
    s = await exactText();
    show('4 one in the batch, one in the box', s);
    check(s.exact.split('\n')[0] === `Re the file ${FILE}, 2 comments:` && /\n2\. Section "Part 2 of notes 2", the part "[^"]+": and one still in the box$/.test(s.exact), '4: the comment in the box is counted in the message the preview shows', s.exact);
    axi('screenshot', path.join(shots, '3-one-in-the-box.png'));
    // the box's own line, "Comment 2 reads:", is that one comment with its pointer
    const own = ev(`return { label: document.getElementById('dock-label').textContent, line: document.getElementById('dock-line').innerText };`);
    check(/Comment 2 reads/.test(own.label) && own.line.startsWith('Re the file ~/lab-docs/notes-2.md, section "Part 2 of notes'), '4: the box shows its own comment with its pointer, as before', JSON.stringify(own));
  } catch (error) {
    check(false, 'the run finished', error.message);
  } finally {
    finish(stop);
  }
})();
