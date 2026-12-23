#!/usr/bin/env node
'use strict';

// Which exchanges an alert began, as the glance feed says and as the pages draw them, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a
// fake Herdr and a leader's conversation of 38 turns with wake-ups in it (pane_lab.py, LAB_LEADER=1). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/glance-starts-check.js <scratch folder> [screenshots folder]
//
// Conn's hidden Watch columns count the turns that end while they are hidden as replies waiting, except the ones an alert or wake-up began (README "The glance feed": `wake_at` and
// `message_at`). The reader writes those two times for each conversation from the `source` of its exchanges. This check puts the two numbers beside what the pages draw:
//   * on the reader page (out/prototype.html) and the lite page a Conn Watch column shows (out/live/index.html), each exchange of the conversation is drawn as a wake-up (a row or a
//     "Wake-up" head), or as an input block that carries its source (captain, firstmate, peer), or as nothing (a divider); the glance's `wake_at` is the newest start of the ones drawn as
//     wake-ups and `message_at` the newest start of the others, whatever the page was built from;
//   * a watcher notice that is answered with a reply that asks Jordan something (the "What I need from you" lists that the owner reported) is drawn as a wake-up with the "Needs you" chip and is
//     still an alert's turn in the glance: `wake_at` moves to it and `message_at` stays; then a message from the person moves `message_at` and leaves `wake_at`; an interrupt moves neither.

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-glance-starts-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, check, startLab, openPage, pick, finish, sleep, until } = make('reader-glance-starts-check');
const CREW1 = 'c4e70000-0001-4000-8000-000000000001';

let outDir;
const readJSON = (...parts) => JSON.parse(fs.readFileSync(path.join(outDir, ...parts), 'utf8'));
const conversation = () => readJSON('live', 's', `${CREW1}.json`);
const glance = () => readJSON('glance.json').conversations.find((c) => c.id === CREW1);

// How the page on screen draws exchange 0..n-1 (the runs of folded wake-ups opened first): "wake" for a wake-up (a fold row or a head), the source class an input block carries, "repeat" for the line a repeated doorbell leaves, "none" for a divider or nothing.
const drawn = (n) => { ev(`document.querySelectorAll('.foldrun > button.fold').forEach(b => b.click()); return true;`); return ev(`const o = []; for (let i = 0; i < ${n}; i++) { const x = document.getElementById('ex-' + i); o.push(!x ? 'none' : x.classList.contains('divider') ? 'repeat' : x.classList.contains('input') ? ([...x.classList].find(c => ['captain', 'firstmate', 'peer'].includes(c)) || 'input') : 'wake'); } return o;`); };

// What the feed should say if the page's drawing is the truth: the newest start among the exchanges drawn as wake-ups, and among those drawn as a message.
function fromPage(kinds, exchanges) {
  let wake = null, message = null;
  kinds.forEach((kind, i) => {
    const at = exchanges[i].at;
    if (kind === 'wake') wake = wake === null ? at : Math.max(wake, at);
    else if (['captain', 'firstmate', 'peer', 'repeat'].includes(kind)) message = message === null ? at : Math.max(message, at);
  });
  return { wake, message };
}

let late = 0;
const logOf = (lab) => path.join(lab.home, '.claude', 'projects', '-lab-crew-1', `${CREW1}.jsonl`);
const builtAt = () => { try { return fs.statSync(path.join(outDir, 'live', 's', `${CREW1}.json`)).mtimeMs; } catch (e) { return 0; } };
// Appends records to the leader's log and waits for the build that follows (the page being open is what makes the server rebuild), then for the page to draw them.
async function append(lab, records) {
  const cwd = JSON.parse(fs.readFileSync(logOf(lab), 'utf8').trim().split('\n').pop()).cwd;
  const before = builtAt();
  fs.appendFileSync(logOf(lab), records.map((r) => JSON.stringify({ ...r, cwd }) + '\n').join(''));
  late += 1;
  for (let i = 0; i < 120 && builtAt() === before; i++) await sleep(250);
  await sleep(2500);
}
const stamp = (secondsFromNow) => new Date(Date.now() + secondsFromNow * 1000).toISOString();
const seconds = (iso) => Date.parse(iso) / 1000;

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  process.env.LAB_LEADER = '1';
  const { port, page, stop, outDir: out, lab } = await startLab(folder);
  outDir = out;
  const lite = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${CREW1}`;
  try {
    // ---- 1. the leader's conversation as the lab built it: the feed and both pages agree
    await openPage(page, '1000x900x1');
    pick('crew-1'); await sleep(1500);
    let s = conversation();
    const n0 = s.exchanges.length;
    const kinds = { full: drawn(n0) };
    const sources = s.exchanges.map((e) => (e.source === 'session' ? 'none' : e.source === 'firstmate' && e.repeat ? 'repeat' : e.source));
    check(n0 >= 30 && s.exchanges.filter((e) => e.source === 'wake').length >= 5, 'the lab leader has a long conversation with wake-ups in it', `exchanges=${n0} wake=${s.exchanges.filter((e) => e.source === 'wake').length}`);
    check(JSON.stringify(kinds.full) === JSON.stringify(sources), 'the reader page draws every exchange as the source its data names: wake-ups as wake-ups, the rest as inputs of their source', JSON.stringify(kinds.full.filter((k, i) => k !== sources[i])));
    let g = glance(), want = fromPage(kinds.full, s.exchanges);
    check(g.wake_at === want.wake && g.message_at === want.message && want.wake !== null && want.message !== null, 'the glance names the newest wake-up and the newest message as the reader page draws them', JSON.stringify({ glance: [g.wake_at, g.message_at], page: [want.wake, want.message] }));
    axi('screenshot', path.join(shots, 'reader-page-before.png'));

    axi('open', 'about:blank'); axi('open', lite);
    await until(`return { ok: document.getElementById('main').children.length > 5 };`, 'the lite page');
    await sleep(900);
    kinds.lite = drawn(n0);
    check(JSON.stringify(kinds.lite) === JSON.stringify(sources), 'the lite page (a Watch column) draws every exchange the same way', JSON.stringify(kinds.lite.filter((k, i) => k !== sources[i])));
    want = fromPage(kinds.lite, s.exchanges);
    check(g.wake_at === want.wake && g.message_at === want.message, 'and the glance matches what the lite page draws', JSON.stringify({ glance: [g.wake_at, g.message_at], page: [want.wake, want.message] }));
    axi('screenshot', path.join(shots, 'lite-page-before.png'));

    // ---- 2. a watcher notice answered with a reply that asks (what the owner reported): a wake-up for the pages and the feed, flagged "Needs you" as before
    const noticeAt = stamp(0);
    await append(lab, [
      { type: 'user', uuid: `u-alert-${late}`, timestamp: noticeAt, origin: { kind: 'task-notification' }, message: { role: 'user', content: '<task-notification>\n<task-id>bq1</task-id>\n<summary>Background command "Acknowledge the handled wake in the background" completed (exit code 0)</summary>\n</task-notification>' } },
      { type: 'assistant', timestamp: stamp(3), message: { role: 'assistant', content: [{ type: 'text', text: 'Jordan, the last alert is cleared and nothing is queued. I took no action on it.\n\n**What I need from you:**\n\n1. **Slack replies:** Should I draft them?\n2. **The release:** Which day do you want it to go out?' }] } },
    ]);
    s = conversation();
    const n1 = s.exchanges.length;
    const alert = s.exchanges[n1 - 1];
    check(n1 === n0 + 1 && alert.source === 'wake' && alert.verdict === 'needs-you', 'the notice and its asking reply are one more exchange: a wake-up the reader flags "Needs you"', JSON.stringify({ n0, n1, source: alert.source, verdict: alert.verdict }));
    g = glance();
    check(g.wake_at === alert.at && g.wake_at === seconds(noticeAt) && g.message_at === want.message, 'the glance moves wake_at to the notice and leaves message_at where it was (an asking reply does not make it a message)', JSON.stringify({ wake_at: g.wake_at, notice: seconds(noticeAt), message_at: g.message_at, was: want.message }));
    const draw = (what) => ev(`const x = document.getElementById('ex-${n1 - 1}'); return { ok: true, there: !!x, wake: !!x && !!x.querySelector('.wake-who'), needs: !!x && !!x.querySelector('.chip.needs'), text: x ? x.textContent.slice(0, 80) : '' };`);
    await until(`return { ok: !!document.getElementById('ex-${n1 - 1}') };`, 'the lite page to draw the notice', 30000);
    let d = draw();
    check(d.there && d.wake && d.needs, 'the lite page draws it as a wake-up, unfolded, with the "Needs you" chip (what the screenshots showed)', JSON.stringify(d));
    await sleep(300); axi('screenshot', path.join(shots, 'lite-page-alert-asks.png'));
    check(JSON.stringify(drawn(n1).slice(0, n0)) === JSON.stringify(sources) && drawn(n1)[n1 - 1] === 'wake', 'and the rest is drawn as before', '');
    axi('open', 'about:blank'); axi('open', page); await until(`return { ok: !!document.getElementById('ex-${n1 - 1}') || document.getElementById('main').children.length > 0 };`, 'the reader page'); pick('crew-1'); await sleep(1500);
    await until(`return { ok: !!document.getElementById('ex-${n1 - 1}') };`, 'the reader page to draw the notice', 30000);
    d = draw();
    check(d.there && d.wake && d.needs, 'the reader page draws it the same way', JSON.stringify(d));
    axi('screenshot', path.join(shots, 'reader-page-alert-asks.png'));
    want = fromPage(drawn(n1), s.exchanges);
    check(g.wake_at === want.wake && g.message_at === want.message, 'the glance matches the reader page after the notice', JSON.stringify({ glance: [g.wake_at, g.message_at], page: [want.wake, want.message] }));

    // ---- 3. the person's own message moves message_at and leaves wake_at
    const askAt = stamp(0);
    await append(lab, [
      { type: 'user', uuid: `u-msg-${late}`, timestamp: askAt, message: { role: 'user', content: 'Yes, draft the Slack replies and ship on Thursday.' } },
      { type: 'assistant', timestamp: stamp(2), message: { role: 'assistant', content: [{ type: 'text', text: 'Drafting them now.' }] } },
    ]);
    s = conversation(); const n2 = s.exchanges.length;
    g = glance();
    check(n2 === n1 + 1 && s.exchanges[n2 - 1].source === 'captain' && g.message_at === seconds(askAt) && g.wake_at === alert.at, 'a message from the person moves message_at to it and leaves wake_at on the notice', JSON.stringify({ n2, message_at: g.message_at, ask: seconds(askAt), wake_at: g.wake_at }));
    await until(`return { ok: !!document.getElementById('ex-${n2 - 1}') };`, 'the reader page to draw the message', 30000);
    want = fromPage(drawn(n2), s.exchanges);
    check(g.wake_at === want.wake && g.message_at === want.message, 'the glance matches the reader page after the message', JSON.stringify({ glance: [g.wake_at, g.message_at], page: [want.wake, want.message] }));

    // ---- 4. an interrupt is a divider: neither moves
    await append(lab, [{ type: 'user', uuid: `u-int-${late}`, timestamp: stamp(0), message: { role: 'user', content: '[Request interrupted by user]' } }]);
    s = conversation();
    const last = s.exchanges[s.exchanges.length - 1];
    g = glance();
    check(last.source === 'session' && g.wake_at === alert.at && g.message_at === seconds(askAt), 'an interrupt is a divider, not a turn: neither time moves', JSON.stringify({ source: last.source, wake_at: g.wake_at, message_at: g.message_at }));
    axi('screenshot', path.join(shots, 'reader-page-final.png'));
    const said = axi('console', '--type', 'error');
    check(!said.split('\n').some((l) => /\[error\]/.test(l)), 'the browser logged no errors', said.split('\n').filter((l) => /\[error\]/.test(l)).slice(0, 3).join(' | '));
  } catch (error) {
    check(false, 'the check ran to the end', String(error && error.stack ? error.stack : error).slice(0, 600));
  }
  finish(stop);
})();
