#!/usr/bin/env node
'use strict';

// The agent's messages between its tool calls, drawn as messages, in a real browser (chrome-devtools-axi, headless), against a lab copy of the reader on
// its own port with a fake Herdr. By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/notes-flow-check.js <scratch folder> [screenshots folder]
//
// Messages were mixed with tool calls. A turn that was still running showed "No reply" and one closed row
// ("22 steps"); the agent's six messages sat inside that list, in small grey quotes between rows of tool calls, and four of them behind "12 more steps". The owner chose
// (option 1): every message is drawn as a message, each run of consecutive calls is one closed row of its own between them, on a running turn and on a finished one,
// the newest 8 messages are drawn and the earlier ones sit behind "N earlier messages". The "No reply" chip stays as it was.
//
// The lab (LAB_NOTES=1, e2e/pane_lab.py) gives crew-1 five turns, every word invented: 0) a finished turn with 11 messages and a closing reply, 1) a finished turn with 3
// messages and a closing reply, 2) a running turn with 1 message and 4 calls, 3) a message typed while it was busy: 1 message and one run of 11 calls, 4) another, in the
// shape the owner reported: 6 messages between 22 calls, in runs of 7, 3, 6, 3, 2 and 1, no reply.
// Pinned at 1440 px and at a 390 px touch phone, light and dark:
//   - the running turn shows its 6 messages in order as messages (markdown drawn, not inside a list, the reply text's colour and a readable size), with a closed row for
//     each run between them, and no tool row on screen until a row is opened;
//   - the "No reply" chip is still there; nothing is drawn as the old grey quoted note;
//   - a run of 11 calls opens to 10 rows and "1 more step"; a step opened from the second run is step 8 of 22 on the sheet;
//   - a finished turn keeps its closing reply on top and draws its messages and runs below it, a line between them; the turn with 11 messages shows the newest 8 and "3 earlier
//     messages", which opens and folds;
//   - a search for words that only a message behind "earlier messages" holds opens it, and folds it back when the search closes;
//   - a run opened and "earlier messages" opened stay open across a reload;
//   - a message and a call the agent writes while the page is open join the running turn (7 messages, the run before it still open);
//   - nothing scrolls sideways, and the rows a finger taps are 44 px on the phone.

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-notes-flow-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-notes-flow-check');

// What pane_lab.py invents (LAB_NOTES): the running turn's messages with the markdown taken off, the sizes of its runs, the long turn's messages.
const TEXTS = [
  'Starting on the catalog import. First I will look at how the loader reads a row.',
  'Status: the loader reads every column and its tests pass. Now I am making import_catalog.py take a folder path instead of a fixed one.',
  'Status: counting the 12 unmatched titles so the summary can list them.',
  'Status: the summary and the title check are done. Now I am packing the release folder.',
  'The checks are running in a separate shell. Next the index file and the folder readme.',
  'The alert came early: the checks are still going. I will wait for them to finish.',
];
const ROWS = ['7 steps', '3 steps', '6 steps · edited 1 file', '3 steps', '2 steps', '1 step'];
const LONG = Array.from({ length: 11 }, (_, n) => `Checked nightly job ${n + 1}: nothing to report.`);

const CARD = (i) => `document.querySelectorAll('#main .reply')[${i}]`;
// What a card draws under its reply: the order of its messages (m) and closed rows (r), the messages, the rows, and what is open.
const flow = (i) => ({
  ...ev(`const c = ${CARD(i)}, f = c.querySelector('.flow');
    return { ok: true, order: [...f.children].map(n => n.classList.contains('agent-msg') ? 'm' : n.classList.contains('steps-box') ? 'r' : n.classList.contains('msgs-earlier') ? 'e' : n.classList.contains('msgs-earlier-body') ? 'b' : '?').join(''),
      msgs: [...c.querySelectorAll('.agent-msg')].map(m => m.textContent.trim()), rows: [...c.querySelectorAll('.steps-row')].map(r => r.querySelector('.what').textContent),
      open: [...c.querySelectorAll('.steps-row')].map(r => r.getAttribute('aria-expanded')).join(','), steps: c.querySelectorAll('.step').length };`),
  ...ev(`const c = ${CARD(i)}, e = c.querySelector('.msgs-earlier');
    return { ok: true, chip: (c.querySelector('.who .chip') || {}).textContent || '', earlier: e ? e.textContent : null, old: c.querySelectorAll('.note-body').length, plain: e ? getComputedStyle(e).borderBottomStyle === 'none' : null };`),
});
const look = (i) => ev(`const c = ${CARD(i)}, m = c.querySelector('.agent-msg'), r = c.querySelector('.steps-row'), box = c.getBoundingClientRect(), md = c.querySelector('.md');
  const inside = [...c.querySelectorAll('.agent-msg, .steps-row')].every(n => { const b = n.getBoundingClientRect(); return b.left >= box.left - 1 && b.right <= box.right + 1; });
  return { ok: true, size: parseFloat(getComputedStyle(m).fontSize), color: getComputedStyle(m).color, replyColor: md ? getComputedStyle(md).color : null, nested: Boolean(m.closest('.steps-body, .step-group')),
    inside, row: Math.round(r.getBoundingClientRect().height), sideways: document.documentElement.scrollWidth > innerWidth + 1, code: Boolean(c.querySelector('.agent-msg code')) };`);
const clickRow = (i, n) => ev(`${CARD(i)}.querySelectorAll('.steps-row')[${n}].click(); return true;`);
const scrollTo = (i) => ev(`const c = ${CARD(i)}, bar = document.querySelector('.bar'); scrollTo(0, c.getBoundingClientRect().top + scrollY - (bar ? bar.getBoundingClientRect().bottom : 130) - 8); return true;`);
const sheetPos = () => ev(`const d = document.querySelector('.step-sheet'); return { ok: true, open: !d.hidden, pos: d.querySelector('.pos').textContent };`);
const sameText = (a, b) => JSON.stringify(a) === JSON.stringify(b);

// A message and one call the agent writes into the running turn while the page is open: the same record shapes pane_lab.py writes.
function writeMore(log) {
  const at = (s) => new Date(Date.now() + s * 1000).toISOString();
  const rec = [
    { type: 'assistant', timestamp: at(0), cwd: '/lab/crew-1', message: { role: 'assistant', stop_reason: 'tool_use', content: [{ type: 'text', text: 'One more message: the package tests passed, so I am writing the readme now.' }] } },
    { type: 'assistant', timestamp: at(1), cwd: '/lab/crew-1', message: { role: 'assistant', stop_reason: 'tool_use', content: [{ type: 'tool_use', id: 'toolu_more1', name: 'Bash', input: { command: 'ls', description: 'Write the readme' } }] } },
    { type: 'user', timestamp: at(2), cwd: '/lab/crew-1', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_more1', content: 'ok' }] } },
  ];
  fs.appendFileSync(log, rec.map((r) => JSON.stringify(r) + '\n').join(''));
}

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  process.env.LAB_NOTES = '1';
  const { page, stop, lab } = await startLab(folder);
  const log = path.join(lab.home, '.claude', 'projects', '-lab-crew-1', `${lab.crew[0]}.jsonl`);
  try {
    let n = 0;
    for (const [vp, tag, size] of [['1440x900x1', '1440', 1440], ['390x844x2,mobile,touch', '390', 390]]) {
      for (const scheme of ['light', 'dark']) {
        const what = `${tag} px ${scheme}`;
        await openPage(page, vp);
        axi('emulate', '--viewport', vp, '--color-scheme', scheme); await sleep(500);
        pick('crew-1'); await sleep(1500);
        n += 1;
        const shot = (name) => axi('screenshot', path.join(shots, `${String(n).padStart(2, '0')}-${tag}-${scheme}-${name}.png`));

        // ---- the running turn of the owner's shape
        let f = flow(4), l = look(4);
        check(f.order === 'mrmrmrmrmrmr', `${what}: the running turn draws a message, a closed row, a message, a closed row ... in order`, f.order);
        check(sameText(f.msgs, TEXTS), `${what}: its six messages are drawn whole and in order, the markdown as markdown`, JSON.stringify(f.msgs.map((m) => m.slice(0, 20))));
        check(l.code, `${what}: the code in a message is drawn as code`);
        check(sameText(f.rows, ROWS) && f.open === 'false,false,false,false,false,false' && f.steps === 0, `${what}: each run is one closed row with its own count, and no tool row is on screen`, JSON.stringify(f.rows));
        check(f.chip === 'No reply' && f.old === 0, `${what}: the "No reply" chip is as it was and nothing is drawn as the old grey quote`, JSON.stringify({ chip: f.chip, old: f.old }));
        const ref = look(1).replyColor;
        check(!l.nested && l.size >= 14 && l.color === ref, `${what}: a message is not inside the list of calls, reads at ${l.size}px and in the closing reply's colour`, JSON.stringify({ nested: l.nested, size: l.size, color: l.color, reply: ref }));
        check(l.inside && !l.sideways, `${what}: the messages and rows stay inside the card and nothing scrolls sideways`, JSON.stringify({ inside: l.inside, sideways: l.sideways }));
        check(size === 390 ? l.row >= 44 : l.row >= 28, `${what}: a row is big enough to tap (${l.row}px)`);
        scrollTo(4); await sleep(300); shot('running');

        // ---- a run opens to its own steps; the sheet counts through the whole turn
        clickRow(4, 1); await sleep(300);
        f = flow(4);
        check(f.open === 'false,true,false,false,false,false' && f.steps === 3, `${what}: opening the second run shows its 3 steps and leaves the others closed`, JSON.stringify({ open: f.open, steps: f.steps }));
        ev(`${CARD(4)}.querySelector('.step').click(); return true;`);
        await until(`const d = document.querySelector('.step-sheet'); return { ok: !d.hidden };`, 'the step sheet');
        check(sheetPos().pos === 'Step 8 of 22', `${what}: a step of the second run is step 8 of the turn's 22 on the sheet`, sheetPos().pos);
        ev(`document.querySelector('.step-sheet [data-act="close"]').click(); return true;`); await sleep(300);
        clickRow(4, 1); await sleep(200);
        check(flow(4).steps === 0, `${what}: the row folds again`);

        // ---- one run of 11 calls: 10 rows and "1 more step"
        clickRow(3, 0); await sleep(300);
        let more = ev(`const c = ${CARD(3)}, b = c.querySelector('.steps-more'); return { ok: true, rows: c.querySelectorAll('.step').length, more: b ? b.textContent : null };`);
        check(more.rows === 10 && more.more === '1 more step', `${what}: a run of 11 calls opens to 10 rows and "1 more step"`, JSON.stringify(more));
        ev(`${CARD(3)}.querySelector('.steps-more').click(); return true;`); await sleep(300);
        more = ev(`const c = ${CARD(3)}; return { ok: true, rows: c.querySelectorAll('.step').length, more: Boolean(c.querySelector('.steps-more')) };`);
        check(more.rows === 11 && !more.more, `${what}: it then shows all 11`, JSON.stringify(more));
        clickRow(3, 0); await sleep(200);

        // ---- a finished turn: the closing reply on top, its messages and runs below
        f = flow(1);
        const order = ev(`const c = ${CARD(1)}; return { ok: true, replyFirst: Boolean(c.querySelector('.md').compareDocumentPosition(c.querySelector('.flow')) & Node.DOCUMENT_POSITION_FOLLOWING), reply: c.querySelector('.md').textContent.slice(0, 30) };`);
        check(order.replyFirst && /^The export is built/.test(order.reply), `${what}: a finished turn keeps its closing reply on top, with the flow below it`, JSON.stringify(order));
        check(f.order === 'mrmrmr' && sameText(f.rows, ['3 steps', '3 steps', '3 steps']) && f.msgs.length === 3, `${what}: its 3 messages and 3 closed rows follow, in order`, JSON.stringify({ order: f.order, rows: f.rows }));
        const line = (i) => ev(`return { ok: true, w: getComputedStyle(${CARD(i)}.querySelector('.flow')).borderTopWidth };`).w;
        check(line(1) === '1px' && line(4) === '0px', `${what}: a line separates the closing reply from its messages, and a turn with no reply has none`, JSON.stringify({ finished: line(1), running: line(4) }));
        scrollTo(1); await sleep(300); shot('finished');

        // ---- the long turn: the newest 8 and "3 earlier messages"
        f = flow(0);
        check(f.earlier === '3 earlier messages' && sameText(f.msgs, LONG.slice(3)) && f.order === 'eb' + 'mr'.repeat(8), `${what}: 11 messages draw the newest 8 and "3 earlier messages"`, JSON.stringify({ earlier: f.earlier, n: f.msgs.length, order: f.order }));
        check(f.plain === true, `${what}: the button is a plain link, not the dashed "earlier turns" row`);
        scrollTo(0); await sleep(300); shot('earlier-closed');
        ev(`${CARD(0)}.querySelector('.msgs-earlier').click(); return true;`); await sleep(300);
        f = flow(0);
        check(f.earlier === 'Hide earlier messages' && sameText(f.msgs, LONG), `${what}: the button opens the 3 earlier messages above the others, in order`, JSON.stringify({ earlier: f.earlier, n: f.msgs.length }));
        scrollTo(0); await sleep(300); shot('earlier-open');
        ev(`${CARD(0)}.querySelector('.msgs-earlier').click(); return true;`); await sleep(300);
        f = flow(0);
        check(f.earlier === '3 earlier messages' && f.msgs.length === 8, `${what}: and folds them again`, JSON.stringify({ earlier: f.earlier, n: f.msgs.length }));
        check(!look(0).sideways, `${what}: nothing scrolls sideways on the long turn`);
      }
    }

    // ---- search, a reload and a message written while the page is open, at 1440 px light
    await openPage(page, '1440x900x1');
    axi('emulate', '--viewport', '1440x900x1', '--color-scheme', 'light'); await sleep(500);
    pick('crew-1'); await sleep(1500);
    ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'f', metaKey: true, bubbles: true, cancelable: true })); return true;`); await sleep(400);
    ev(`const q = document.getElementById('search-input'); q.value = 'checked nightly job 2'; q.dispatchEvent(new Event('input', { bubbles: true })); return true;`); await sleep(1200);
    let f = flow(0);
    check(f.earlier === 'Hide earlier messages' && f.msgs.length === 11 && f.steps === 0, 'a search for words only a message behind "earlier messages" holds opens just that, in place (no tool row opens)', JSON.stringify({ earlier: f.earlier, n: f.msgs.length, steps: f.steps }));
    check(ev(`const m = [...${CARD(0)}.querySelectorAll('.agent-msg')].find(x => /job 2:/.test(x.textContent)); const b = m.getBoundingClientRect(); return b.top >= 0 && b.bottom <= innerHeight;`) === true, 'and scrolls to the message');
    axi('screenshot', path.join(shots, '09-1440-light-search.png'));
    ev(`document.getElementById('search-close').click(); return true;`); await sleep(500);
    f = flow(0);
    check(f.earlier === '3 earlier messages' && f.msgs.length === 8, 'closing the search folds the earlier messages back', JSON.stringify({ earlier: f.earlier, n: f.msgs.length }));

    clickRow(4, 0); ev(`${CARD(0)}.querySelector('.msgs-earlier').click(); return true;`); await sleep(400);
    axi('open', 'about:blank'); axi('open', page);
    await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main').children.length > 0 };`, 'the page again');
    await sleep(1200);
    f = flow(4);
    check(f.open.split(',')[0] === 'true' && f.steps === 7, 'a reload keeps the run that was open', JSON.stringify({ open: f.open, steps: f.steps }));
    check(flow(0).earlier === 'Hide earlier messages', 'and the earlier messages that were open');
    clickRow(4, 0); ev(`${CARD(0)}.querySelector('.msgs-earlier').click(); return true;`); await sleep(300);

    clickRow(4, 5); await sleep(200);
    writeMore(log);
    await until(`return { ok: ${CARD(4)}.querySelectorAll('.agent-msg').length === 7 };`, 'the new message on the running turn', 30000);
    f = flow(4);
    check(f.msgs.length === 7 && /^One more message/.test(f.msgs[6]) && f.order === 'mrmrmrmrmrmrmr' && f.rows[6] === '1 step', 'a message and a call written while the page is open join the running turn, after the others', JSON.stringify({ n: f.msgs.length, order: f.order, rows: f.rows }));
    check(f.open.split(',')[5] === 'true', 'and the run that was open stays open', f.open);
    scrollTo(4); await sleep(300);
    axi('screenshot', path.join(shots, '10-1440-light-live.png'));
  } catch (error) {
    check(false, 'the run finished', error.message);
    try { axi('screenshot', path.join(shots, '99-stuck.png')); } catch (e) { /* no page */ }
  }
  finish(stop);
})();
