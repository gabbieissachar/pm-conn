#!/usr/bin/env node
'use strict';

// An idle reader page writes nothing to its own DOM, and a real change still reaches it, in a real browser (chrome-devtools-axi) against a lab copy of the reader on its own port with
// a fake Herdr (nothing is typed into a real pane; the owner's server is not touched). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/idle-writes-check.js <new scratch folder> [idle seconds] [exchanges in the conversation]
//
// Why: the page polls the server every 2 seconds and redraws its header and message bar each time. It used to write 37 properties on every poll, 36 of them what the element already
// held (an attribute set to its own value, a text replaced by the same words), and a browser that is told to write lays the whole page out and paints it again: on a conversation of
// 3,009 turns that was 130 to 300 ms of the main thread a poll, about 10 % of a core in headless Chrome, for a page nobody was touching (task reader-idle-cpu). This run shows:
//   1. in the idle seconds, no write set a value to itself, and at most one write came at all (the "Synced hh:mm" time, which changes once a minute);
//   2. that time has no seconds;
//   3. a real change still reaches the page within a poll: text typed in the box turns Send and Add on and clearing it turns them off, Add starts the batch (its note, its count, the
//      "Exact text" preview, Send's label), and a state change of the pane (the lab's fake Herdr, `world.json`) changes the dock's line, Send and the session picker's label.
// The number of exchanges (the third argument) makes the page longer: the writes are the same at any length, what they cost is not (live-page-measure.js and the task's measurement).

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-idle-writes-lab'));
const idleSeconds = Number(process.argv[3] || 10);
if (process.argv[4]) process.env.LAB_BIG_EXCHANGES = process.argv[4];
const { ev, until, check, startLab, openPage, finish, sleep } = make('reader-idle-writes-check');

// chrome-devtools-axi drops an argument of about 900 characters: a script goes in as pieces and is evaluated in the page.
const inject = (text) => {
  ev(`window.__src = ''; return true;`);
  for (let i = 0; i < text.length; i += 600) ev(`window.__src += ${JSON.stringify(text.slice(i, i + 600))}; return window.__src.length;`);
  return ev(`return (0, eval)(window.__src);`);
};

// Every write the page makes to its own document, with what the element held before and holds now.
const WATCH = `(() => {
  const name = (n) => { const el = n.nodeType === 1 ? n : n.parentElement; return el ? (el.id ? '#' + el.id : el.tagName.toLowerCase() + '.' + String(el.className).split(' ')[0]) : '?'; };
  const words = (nodes) => [...nodes].map((n) => (n.textContent || '').slice(0, 40)).join('|');
  window.__writes = [];
  new MutationObserver((records) => {
    for (const r of records) {
      if (r.type === 'attributes') window.__writes.push({ at: name(r.target), kind: 'attribute ' + r.attributeName, was: String(r.oldValue), now: String(r.target.getAttribute(r.attributeName)) });
      else if (r.type === 'characterData') window.__writes.push({ at: name(r.target), kind: 'text', was: String(r.oldValue).slice(0, 40), now: String(r.target.data).slice(0, 40) });
      else window.__writes.push({ at: name(r.target), kind: 'children', was: words(r.removedNodes), now: words(r.addedNodes) });
    }
  }).observe(document, { subtree: true, childList: true, attributes: true, attributeOldValue: true, characterData: true, characterDataOldValue: true });
  // A short answer (the tool cuts a long one): the totals, the writes by target and the first few that changed something.
  window.__report = () => {
    const by = {};
    for (const w of window.__writes) { const k = w.at + ' ' + w.kind + (w.was === w.now ? ' (same value)' : ''); by[k] = (by[k] || 0) + 1; }
    return { total: window.__writes.length, same: window.__writes.filter((w) => w.was === w.now).length, by, changed: window.__writes.filter((w) => w.was !== w.now).slice(0, 4) };
  };
  return true;
})()`;

const dock = (id) => `document.getElementById('dock-${id}')`;
// What the message bar, the badge and the picker show now.
const VIEW = `window.__view = () => {
  const d = (id) => document.getElementById('dock-' + id), sel = document.querySelector('select[name=session]');
  return { send: d('send').disabled, sendText: d('send').textContent, add: d('add').disabled, status: d('status').textContent, note: d('note').hidden ? '' : d('note').textContent,
    batch: !d('batch').hidden, toggle: d('preview-toggle').hidden ? '' : d('preview-toggle').textContent, expanded: d('preview-toggle').getAttribute('aria-expanded'), preview: !d('preview').hidden,
    live: document.getElementById('live').textContent, picker: sel && sel.options[sel.selectedIndex] ? sel.options[sel.selectedIndex].text : null };
}; true`;
const view = () => ev(`return window.__view();`);

(async () => {
  const started = await startLab(folder, {});
  const { lab, port, stop } = started;
  try {
    const url = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`;
    await openPage(url);
    await until(`return { ok: document.getElementById('live').textContent === 'live' && !!document.getElementById('dock-status').textContent };`, 'the first state poll', 20000);
    const turns = ev(`return document.querySelectorAll('#main > [id^="ex-"]').length;`);
    const elements = ev(`return document.getElementsByTagName('*').length;`);
    process.stdout.write(`the page: ${turns} turns, ${elements} elements\n`);

    // 1 and 2: idle.
    inject(VIEW);
    inject(WATCH);
    await sleep(idleSeconds * 1000);
    const report = ev(`return window.__report();`);
    process.stdout.write(`idle ${idleSeconds} s: ${report.total} writes, ${report.same} of them to the value the element held${report.total ? '\n' + JSON.stringify(report.by, null, 1) : ''}\n`);
    check(report.same === 0, 'no write sets a value to itself while the page idles', `${report.same} of ${report.total} in ${idleSeconds} s`);
    check(report.total <= 1, 'an idle page makes at most one write (the synced minute) in the window', JSON.stringify(report.changed));
    const synced = ev(`return document.getElementById('asof-text').textContent;`);
    check(/^Synced \d\d:\d\d$/.test(synced), 'the synced time has hours and minutes, no seconds', JSON.stringify(synced));

    // 3: a real change still reaches the page.
    const text = 'a note for the batch';
    ev(`const b = ${dock('text')}; b.focus(); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    await until(`const d = (id) => document.getElementById('dock-' + id); return { ok: !d('send').disabled && !d('add').disabled };`, 'Send and Add to turn on when text is typed', 5000);
    check(true, 'typing in the box turns Send and Add on');
    ev(`const b = ${dock('text')}; b.value = ''; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    await until(`const d = (id) => document.getElementById('dock-' + id); return { ok: d('send').disabled && d('add').disabled };`, 'Send and Add to turn off when the box is cleared', 5000);
    check(true, 'clearing the box turns them off again');

    ev(`const b = ${dock('text')}; b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); ${dock('add')}.click(); return true;`);
    await until(`const d = (id) => document.getElementById('dock-' + id); return { ok: !d('batch').hidden && !d('note').hidden && d('send').textContent === 'Send 1' };`, 'the batch to start', 5000);
    let v = view();
    check(v.batch && v.sendText === 'Send 1' && /^1 comment/.test(v.note) && v.toggle === 'Exact text' && v.expanded === 'false', 'Add starts the batch: its heading, its note, Send 1 and the Exact text toggle', JSON.stringify({ sendText: v.sendText, note: v.note, toggle: v.toggle, expanded: v.expanded }));
    ev(`${dock('preview-toggle')}.click(); return true;`);
    await until(`const d = (id) => document.getElementById('dock-' + id); return { ok: !d('preview').hidden && d('preview-toggle').textContent === 'Hide exact text' };`, 'the preview to open', 5000);
    v = view();
    check(v.preview && v.expanded === 'true' && v.note === '', 'Exact text opens the preview, says Hide exact text and takes the note away', JSON.stringify({ expanded: v.expanded, note: v.note }));
    ev(`${dock('preview-toggle')}.click(); return true;`);
    await until(`const d = (id) => document.getElementById('dock-' + id); return { ok: d('preview').hidden && d('preview-toggle').textContent === 'Exact text' };`, 'the preview to close', 5000);
    check(true, 'and a second press closes it again');

    // A reply being answered keeps its pointer chip and its "Sends exactly" line in the bar: that part of the bar is drawn on every poll too, and writes nothing while it sits there.
    ev(`const b = document.querySelector('#main .reply-to'); if (b) b.click(); return Boolean(b);`);
    await until(`return { ok: !document.getElementById('dock-chip').hidden };`, 'the pointer chip', 5000);
    ev(`window.__writes.length = 0; return true;`);
    await sleep(Math.min(idleSeconds, 8) * 1000);
    const withChip = ev(`return window.__report();`);
    check(withChip.total <= 1 && withChip.same === 0, 'with a reply pointer in the bar an idle page still writes nothing it already holds', `${withChip.total} writes, ${withChip.same} to the value held ${JSON.stringify(withChip.by)}`);
    // Words typed after a long pointer: the line shows the pointer as one button that opens on a tap, and that button sits in the bar through every poll without being built again.
    // A pointer is long when it names a passage: the lab's replies are short, so the longest run of text in the last reply gets a few more words (in the page only), is selected and "Comment on this" is pressed (the page's own mouseup and button).
    ev(`const r = [...document.querySelectorAll('#main .reply')].pop(), w = document.createTreeWalker(r, NodeFilter.SHOW_TEXT); let n, best = null; while ((n = w.nextNode())) if (!best || n.nodeValue.length > best.nodeValue.length) best = n; best.nodeValue += ' with a few more words after it, enough that the passage makes the pointer long'; const s = getSelection(); s.removeAllRanges(); const g = document.createRange(); g.setStart(best, 0); g.setEnd(best, best.nodeValue.length); s.addRange(g); best.parentElement.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); return s.toString().length;`);
    await until(`return { ok: !document.getElementById('float-comment').hidden };`, 'Comment on this', 5000);
    ev(`document.getElementById('float-comment').click(); return true;`);
    ev(`const b = ${dock('text')}; b.focus(); b.value = 'and my answer'; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    await sleep(500);
    await until(`return { ok: Boolean(document.querySelector('#dock-line .dock-fold')) };`, 'the folded pointer beside the typed words', 5000);
    await sleep(3000);  // the selection started Copy on select's countdown chip, which is its own writes
    ev(`window.__writes.length = 0; return true;`);
    await sleep(Math.min(idleSeconds, 8) * 1000);
    const foldedIdle = ev(`return window.__report();`);
    check(foldedIdle.total <= 1 && foldedIdle.same === 0, 'a folded pointer is not drawn again while the page idles', `${foldedIdle.total} writes, ${foldedIdle.same} to the value held ${JSON.stringify(foldedIdle.by)}`);
    const fold = (open) => `const f = document.querySelector('#dock-line .dock-fold'); return { ok: Boolean(f) && f.getAttribute('aria-expanded') === '${open}' };`;
    ev(`document.querySelector('#dock-line .dock-fold').click(); return true;`);
    await until(fold('true'), 'a tap to open the whole pointer', 5000);
    check(ev(`return document.querySelector('#dock-line .dock-fold').textContent.length;`) > 60, 'a tap on the folded pointer opens all of it');
    ev(`document.querySelector('#dock-line .dock-fold').click(); return true;`);
    await until(fold('false'), 'a second tap to fold it again', 5000);
    check(true, 'and a second tap folds it again');
    // Something outside the painters changes the bar between two polls: the next poll puts it right, because the helper compares with the element and not with what was drawn last.
    ev(`const f = document.querySelector('#dock-line .dock-fold'); f.textContent = 'changed from outside'; f.setAttribute('aria-expanded', 'true'); return true;`);
    await until(fold('false'), 'the next poll to put the folded pointer right', 8000);
    check(ev(`return document.querySelector('#dock-line .dock-fold').textContent !== 'changed from outside';`), 'a folded pointer changed from outside is drawn again by the next poll');
    ev(`document.getElementById('live').textContent = 'odd'; document.getElementById('asof-text').textContent = 'odd'; document.getElementById('dock').hidden = true; return true;`);
    await until(`return { ok: document.getElementById('live').textContent === 'live' && /^Synced \\d\\d:\\d\\d$/.test(document.getElementById('asof-text').textContent) && !document.getElementById('dock').hidden };`, 'the next poll to put the badge, the synced time and the bar right', 8000);
    check(true, 'the badge, the synced time and the bar, changed from outside, are put right by the next poll');
    ev(`const b = ${dock('text')}; b.value = ''; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    // The pane's state changes in Herdr (the lab starts it idle): the next poll brings each change to the dock's line, to Send and to the picker's label. The line shows the
    // answer to the last Add until the box is touched, so an input event (the box is empty) gives it back to the pane's state first.
    ev(`const b = ${dock('text')}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    const world = JSON.parse(fs.readFileSync(lab.world, 'utf8'));
    const pane = world.sessions[0].panes.find((p) => p.agent_session === lab.crew[0]);
    const setStatus = (status) => { pane.agent_status = status; fs.writeFileSync(lab.world, JSON.stringify(world)); };
    setStatus('working');
    await until(`const d = (id) => document.getElementById('dock-' + id); const s = document.querySelector('select[name=session]'); return { ok: /working/.test(d('status').textContent) && /^Working/.test(s.options[s.selectedIndex].text) };`, 'the dock and the picker to say working', 12000);
    v = view();
    check(/working/.test(v.status) && /^Working/.test(v.picker || '') && v.send === false, 'a pane that starts working: the dock line and the picker say so and Send (a batch of one) is on', JSON.stringify({ status: v.status, picker: v.picker, send: v.send }));
    setStatus('blocked');
    await until(`const d = (id) => document.getElementById('dock-' + id); return { ok: /permission prompt/.test(d('status').textContent) };`, 'the dock to say the pane is at a prompt', 12000);
    v = view();
    check(v.send === true && /^Waiting for you/.test(v.picker || ''), 'a pane at a prompt: the dock says so, Send is off and the picker says Waiting for you', JSON.stringify({ status: v.status, send: v.send, picker: v.picker }));
    setStatus('idle');
    await until(`const d = (id) => document.getElementById('dock-' + id); const s = document.querySelector('select[name=session]'); return { ok: /idle/.test(d('status').textContent) && !d('send').disabled && /^Idle/.test(s.options[s.selectedIndex].text) };`, 'the dock and the picker to say idle and Send to turn on', 12000);
    v = view();
    check(/idle/.test(v.status) && /^Idle/.test(v.picker || '') && v.send === false, 'and idle again: the dock line, the picker and Send are back', JSON.stringify({ status: v.status, picker: v.picker, send: v.send }));
  } catch (error) {
    check(false, 'the run finished', String(error && error.message || error));
  }
  finish(stop);
})();
