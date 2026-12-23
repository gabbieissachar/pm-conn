#!/usr/bin/env node
'use strict';

// Several comments on one reply, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr (nothing is typed into a
// real pane; the owner's server is not touched). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/reply-batch-check.js <scratch folder> [screenshots folder] [lite]
//
// With `lite` it runs on the lite page (what a Watch column shows) instead of the full page, and looks at the kept batch in a 330 px column too.
//
// What the owner met (2026-11-19): several comments on the same reply each repeated the whole header in the message: the "[From before this session's last compaction; its
// log: ...]" line, the "Re your reply at <time> ("<first words>"), which asked: "<all the reply's questions>"" intro, then the part and the comment. The header is
// said once now and each comment carries only its part. The lab (pane_lab.py, LAB_COMPACT and LAB_DOCS) has crew-1 compacted once: two replies that ask come before the
// compaction (the session no longer holds them, so a comment names the log and what the reply asked), and the latest reply, which the session still holds, names three
// markdown files. The run looks at the batch list, "Exact text" and the text the fake Herdr recorded for the pane for:
//   1. three comments on one reply the session no longer holds (two passages and the reply as a whole), then a reload, then Send;
//   2. two comments on a reply the session still holds;
//   3. two comments each on two replies (two headed groups, the numbers running on);
//   4. a comment on one reply, one on another, one on the first again (not in a row: nothing is grouped);
//   5. two comments on a reply, then two on a file (a headed group each);
//   6. one comment on a reply (unchanged), and one in the batch with one in the box (the preview counts what is in the box).
// It prints what it saw, so the same run on the old page is the reproduction.
//
// A Send to the lab's fake Herdr (a node script given the message as an argument) is checked only for messages under about 1 KB: some security software kills a node
// script started with more than about 1 KB of arguments (exit 137) before it runs, which the reader reports as "Herdr did not accept the message", whatever the page sent.
// The long note that names a log in the lab (the lab's folder is deep) is most of a message, so a batch of two replies is longer than that and is checked in "Exact text" alone.

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-reply-batch-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const LITE = process.argv[4] === 'lite';
const { axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-reply-batch-check');

const type = (text) => ev(`const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const press = (id) => ev(`document.getElementById(${JSON.stringify(id)}).click(); return true;`);
const waitButton = () => until(`const f = document.getElementById('float-comment'); return { ok: !f.hidden };`, 'the Comment on this button');
// Select words in the nth paragraph or list item of the nth reply card of the conversation, as a mouse would.
const selectIn = async (reply, block, from, to) => {
  ev(`const card = [...document.querySelectorAll('#main .reply')][${reply}]; const el = [...card.querySelectorAll('.md p, .md li')][${block}]; const n = document.createTreeWalker(el, NodeFilter.SHOW_TEXT).nextNode();
    const r = document.createRange(); r.setStart(n, ${from}); r.setEnd(n, ${to}); const s = getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); return true;`);
  await waitButton();
};
// Select words in the nth section of the file on screen (the first paragraph under the nth "## Part" heading).
const selectInPart = async (part) => {
  ev(`const h = [...document.querySelectorAll('.doc-body h2')][${part - 1}]; let p = h.nextElementSibling; while (p && p.tagName !== 'P') p = p.nextElementSibling;
    const n = document.createTreeWalker(p, NodeFilter.SHOW_TEXT).nextNode(); const r = document.createRange(); r.setStart(n, 2); r.setEnd(n, 34);
    const s = getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); return true;`);
  await waitButton();
};
const add = async (words) => { type(words); await sleep(150); press('dock-add'); await sleep(300); };
const commentOnReply = async (reply, block, from, to, words) => { await selectIn(reply, block, from, to); press('float-comment'); await sleep(250); await add(words); };
// The whole reply: the card's Reply button with nothing selected.
const commentOnWholeReply = async (reply, words) => {
  ev(`getSelection().removeAllRanges(); document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); [...document.querySelectorAll('#main .reply')][${reply}].querySelector('.reply-to').click(); return true;`); await sleep(250);
  await add(words);
};
const commentOnPart = async (part, words) => { await selectInPart(part); press('float-comment'); await sleep(250); await add(words); };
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
const batchGone = () => ev(`return document.getElementById('dock-batch').hidden;`);
const exactText = async () => {
  ev(`const t = document.getElementById('dock-preview-toggle'); if (document.getElementById('dock-preview').hidden) t.click(); return true;`); await sleep(300);
  return ev(BATCH);
};
const count = (text, re) => (text.match(re) || []).length;
const show = (tag, s) => process.stdout.write(`      ${tag}: batch list ${JSON.stringify(s.groups)} ${JSON.stringify(s.items)}\n      ${tag}: exact text:\n${s.exact.split('\n').map((l) => '        | ' + l).join('\n')}\n`);
const AT = '(?:[A-Z][a-z]{2} \\d{1,2} [A-Z][a-z]{2} )?\\d\\d:\\d\\d';             // "10:04", or "Wed 18 Nov 10:04" when the reply is from another day
const NOTE = "\\[From before this session's last compaction; its log: [^\\]]+\\] ";

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  process.env.LAB_COMPACT = '1';
  process.env.LAB_DOCS = '3';
  const { lab, page, port, stop } = await startLab(folder);
  const liteUrl = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`;  // crew-1's conversation, the compacted one
  const openAt = async (viewport) => {
    if (!LITE) { await openPage(page, viewport); pick('crew-1'); await sleep(900); return; }
    axi('open', 'about:blank'); axi('emulate', '--viewport', viewport); axi('open', liteUrl); await sleep(2500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    await until(`return { ok: document.getElementById('dock') && !document.getElementById('dock').hidden };`, 'the lite page message box', 30000);
    await sleep(800);
  };
  const calls = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/\n(?=(?:KEYS|PROMPT|TEXT) )/) : [])
    .filter((l) => /^(PROMPT|TEXT) /.test(l)).map((l) => l.replace(/^(PROMPT|TEXT) \S+ \S+ /, '').replace(/\n+$/, ''));
  const SEND_LIMIT = 1000;
  const send = async (tag, exact) => {
    if (exact.length >= SEND_LIMIT) { process.stdout.write(`      ${tag}: not sent here (${exact.length} characters is more than the lab's fake Herdr takes as an argument on this machine)\n`); return null; }
    const before = calls().length;
    press('dock-send'); await sleep(300);
    press('dock-add');
    for (let i = 0; i < 40 && calls().length === before; i++) await sleep(250);
    const got = calls().slice(before);
    for (let i = 0; i < 40 && !batchGone(); i++) await sleep(250);
    process.stdout.write(`      ${tag}: the pane was given ${JSON.stringify(got)}${got.length ? '' : '; the bar said: ' + ev(`return document.getElementById('dock-status').textContent;`)}\n`);
    return got;
  };
  const openList = () => { ev(`const t = document.getElementById('dock-batch-toggle'); if (document.getElementById('dock-batch-list').hidden) t.click(); return true;`); return sleep(200); };
  try {
    await openAt('1440x900x1');
    const cards = ev(`return [...document.querySelectorAll('#main .reply')].map(c => c.querySelector('.md').textContent.slice(0, 40));`);
    process.stdout.write(`      the conversation's replies: ${JSON.stringify(cards)}\n`);
    check(cards.length >= 3 && /rollout plan/.test(cards[0]) && /Kitchen is first/.test(cards[1]) && /notes are written/i.test(cards[cards.length - 1]), 'the lab conversation has the two replies from before the compaction and the latest reply', JSON.stringify(cards));
    const last = cards.length - 1;

    // ---- 1. three comments on one reply the session no longer holds: two passages and the reply as a whole
    await commentOnReply(0, 0, 4, 20, 'say which rooms');
    await commentOnReply(0, 1, 0, 24, 'Kitchen');
    await commentOnWholeReply(0, 'otherwise fine');
    await openList();
    let s = await exactText();
    show('1 three comments, one reply that is gone', s);
    axi('screenshot', path.join(shots, '1-three-comments-one-reply.png'));
    const first1 = s.exact.split('\n')[0];
    check(new RegExp(`^${NOTE}Re your reply at ${AT} \\("The rollout plan is drafted\\. Two things are open\\."\\), which asked: "[^\\n]+", 3 comments:$`).test(first1), '1: the first line has the note, the reply, what it asked and the count, once', first1);
    check(count(s.exact, /\[From before/g) === 1 && count(s.exact, /Re your reply/g) === 1 && count(s.exact, /which asked/g) === 1, '1: the note, the reply and the questions are in the message once each', JSON.stringify([count(s.exact, /\[From before/g), count(s.exact, /Re your reply/g), count(s.exact, /which asked/g)]));
    check(/\n1\. The part "[^"]+": say which rooms\n/.test(s.exact) && /\n2\. The part "[^"]+": Kitchen\n/.test(s.exact) && /\n3\. The reply as a whole: otherwise fine$/.test(s.exact), '1: each comment carries only its part (or "The reply as a whole") and its words', s.exact);
    check(s.items.length === 3 && s.items.every((i) => !/Re your reply|From before|which asked/.test(i)) && s.groups.length === 1 && /^Re your reply at .*"The rollout plan is drafted/.test(s.groups[0]) && !/From before/.test(s.groups[0]), '1: the batch list names the reply once, on a line above the comments, and its rows hold only the parts', JSON.stringify(s));
    await openAt('1440x900x1');
    s = await exactText();
    check(ev(`return document.getElementById('dock-chip').hidden && document.getElementById('dock-text').value === '';`), '1: after a reload the box is empty, with no pointer chip left over');
    check(s.items.length === 3 && s.exact.split('\n')[0] === first1 && count(s.exact, /Re your reply/g) === 1, '1: after a reload the kept batch reads the same', s.exact.split('\n')[0]);
    const text1 = s.exact;
    if (LITE) {
      await openAt('330x800x1');
      await openList();
      s = await exactText();
      const col = ev(`return { sw: document.documentElement.scrollWidth, iw: innerWidth, group: [...document.querySelectorAll('#dock-batch-list li.group')].map(li => { const r = li.getBoundingClientRect(); return [Math.round(r.left), Math.round(r.right)]; }) };`);
      check(col.sw <= col.iw && col.group.length === 1 && col.group[0][1] <= col.iw, 'a 330 px column: the batch list shows the reply once, and nothing runs off the side', JSON.stringify(col));
      check(s.exact === text1, 'a 330 px column: the kept batch reads the same', s.exact.split('\n')[0]);
      axi('screenshot', path.join(shots, '1b-lite-330.png'));
      await openAt('1440x900x1');
    }
    let got = await send('1', s.exact);
    check(got && got.length === 1 && got[0] === text1, '1: the pane was given exactly what "Exact text" showed, in one message', JSON.stringify(got));
    if (got) check(batchGone(), '1: the batch is gone after the send');
    else { press('dock-batch-clear'); await sleep(200); press('dock-batch-clear'); await sleep(300); }

    // ---- 2. two comments on a reply the session still holds
    await commentOnReply(last, 0, 0, 10, 'which ones?');
    await commentOnReply(last, 0, 10, 22, 'and these?');
    await openList();
    s = await exactText();
    show('2 two comments, one reply that is held', s);
    check(new RegExp(`^Re your reply at ${AT} \\("The notes are written:"\\), 2 comments:\\n\\n1\\. The part "[^"]+": which ones\\?\\n\\n2\\. The part "[^"]+": and these\\?$`).test(s.exact), '2: a reply the session holds is named once with the count, its comments carry only their parts', s.exact);
    got = await send('2', s.exact);
    check(got && got.length === 1 && got[0] === s.exact, '2: the pane was given exactly what "Exact text" showed', JSON.stringify(got));
    if (!got) { press('dock-batch-clear'); await sleep(200); press('dock-batch-clear'); await sleep(300); }

    // ---- 3. two comments each on two replies: two headed groups
    await commentOnReply(0, 0, 4, 20, 'first reply, first');
    await commentOnReply(0, 3, 0, 12, 'first reply, second');
    await commentOnReply(1, 0, 0, 20, 'second reply, first');
    await commentOnReply(1, 1, 3, 20, 'second reply, second');
    await openList();
    s = await exactText();
    show('3 two replies, two comments each', s);
    axi('screenshot', path.join(shots, '3-two-replies.png'));
    const lines3 = s.exact.split('\n');
    check(lines3[0] === '4 comments:' && new RegExp(`^${NOTE}Re your reply at ${AT} \\("The rollout plan is drafted\\. Two things are open\\."\\), which asked: .*, comments 1 to 2:$`).test(lines3[2]) && new RegExp(`^${NOTE}Re your reply at ${AT} \\("Kitchen is first and the lamp goes\\."\\), which asked: .*, comments 3 to 4:$`).test(lines3[8]), '3: each reply has its own headed group, with the note and what it asked, and the count line stays', s.exact);
    check(count(s.exact, /Re your reply/g) === 2 && count(s.exact, /\[From before/g) === 2, '3: each reply is named once', String(count(s.exact, /Re your reply/g)));
    check(['1. The part', '2. The part', '3. The part', '4. The part'].every((n, i) => lines3.some((l) => l.startsWith(n))), '3: the numbers run on through the whole message', s.exact);
    check(s.groups.length === 2 && s.items.length === 4, '3: the batch list has a line for each reply and four rows', JSON.stringify(s));
    press('dock-batch-clear'); await sleep(200); press('dock-batch-clear'); await sleep(300);

    // ---- 4. one reply, another, the first again: not in a row, so nothing is grouped
    await commentOnReply(0, 0, 4, 20, 'a');
    await commentOnReply(1, 0, 0, 20, 'b');
    await commentOnReply(0, 3, 0, 12, 'c');
    s = await exactText();
    show('4 not in a row', s);
    check(s.exact.startsWith('3 comments:\n\n1. [From before') && count(s.exact, /Re your reply/g) === 3 && s.groups.length === 0 && !/comments \d to \d/.test(s.exact), '4: comments that are not in a row keep their own pointers, as before', s.exact);
    press('dock-batch-clear'); await sleep(200); press('dock-batch-clear'); await sleep(300);

    // ---- 5. two comments on a reply, then two on a file
    await commentOnReply(0, 0, 4, 20, 'on the reply');
    await commentOnReply(0, 3, 0, 12, 'on the reply again');
    await view('tab-doc');
    await openNotes(2);
    await commentOnPart(1, 'on the file');
    await commentOnPart(2, 'on the file again');
    await openList();
    s = await exactText();
    show('5 a reply then a file', s);
    axi('screenshot', path.join(shots, '5-reply-then-file.png'));
    const lines5 = s.exact.split('\n');
    check(lines5[0] === '4 comments:' && /, comments 1 to 2:$/.test(lines5[2]) && /^\[From before.*Re your reply at/.test(lines5[2]) && lines5[8] === 'Re the file ~/lab-docs/notes-2.md, comments 3 to 4:', '5: the reply and the file each have a headed group', s.exact);
    check(s.groups.length === 2 && s.items.length === 4, '5: the batch list has a line for the reply and a line for the file', JSON.stringify(s));
    got = await send('5', s.exact);
    if (got) check(got.length === 1 && got[0] === s.exact, '5: the pane was given exactly what "Exact text" showed', JSON.stringify(got));
    else { press('dock-batch-clear'); await sleep(200); press('dock-batch-clear'); await sleep(300); }

    // ---- 6. one comment on a reply as before, then one in the batch and one in the box
    await view('tab-reader');
    await commentOnReply(0, 0, 4, 20, 'only one');
    s = await exactText();
    show('6 one comment', s);
    check(new RegExp(`^${NOTE}Re your reply at ${AT} \\("The rollout plan is drafted\\. Two things are open\\."\\), which asked: "[^\\n]+", the part "[^"]+": only one$`).test(s.exact), '6: one comment is a plain message with its own pointer (no count line)', s.exact);
    await selectIn(0, 3, 0, 12); press('float-comment'); await sleep(250); type('and one still in the box'); await sleep(300);
    s = await exactText();
    show('6 one in the batch, one in the box', s);
    check(/, 2 comments:\n\n1\. The part "[^"]+": only one\n\n2\. The part "[^"]+": and one still in the box$/.test(s.exact) && count(s.exact, /Re your reply/g) === 1, '6: the comment in the box is counted in the message the preview shows', s.exact);
    const own = ev(`return { label: document.getElementById('dock-label').textContent, line: document.getElementById('dock-line').innerText };`);
    check(/Comment 2 reads/.test(own.label) && /^\[From before|^Re your reply/.test(own.line), '6: the box shows its own comment with its pointer, as before', JSON.stringify(own).slice(0, 300));
  } catch (error) {
    check(false, 'the run finished', error.message);
  } finally {
    finish(stop);
  }
})();
