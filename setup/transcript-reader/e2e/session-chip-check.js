#!/usr/bin/env node
'use strict';

// The message bar's session chip in a real browser (chrome-devtools-axi, headless), against a lab copy of the reader on a free port with a fake Herdr (pane_lab.py): The owner's
// reader, Herdr and logs are not touched. By hand, not part of any suite:
//
//   node setup/transcript-reader/e2e/session-chip-check.js <new scratch folder> [screenshots folder]
//
// Each drawn state, at desktop and phone width, light and dark, with the dictation script's EN chip beside it: a live pane a made-up Firstmate home supervises (effort,
// the status line's context percentage, roll-overs), a second account no home supervises (the token count, no roll-over item), a session with no reply yet, an unknown model, a
// Codex session, a conversation no pane runs, a long status line, the card by hover, tap and Esc, and the widths just over a phone's.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'conn-session-chip-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, check, startLab, finish, sleep } = make('conn-session-chip-check');
const dictation = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'Resources', 'dictation', 'page.js'), 'utf8');

// Each made-up reply of a log names <model> (null leaves the log as it is but for its replies, which are taken away: a session nobody has answered yet).
const rewrite = (file, change) => {
  const { atime, mtime } = fs.statSync(file);
  fs.writeFileSync(file, change(fs.readFileSync(file, 'utf8').split('\n').filter(Boolean).map((line) => JSON.parse(line))).map((record) => JSON.stringify(record) + '\n').join(''));
  fs.utimesSync(file, atime, mtime);
};
// <effort> and <tokens> (the context in use, mostly read from cache) as Claude Code writes them on a reply.
const answeredBy = (model, effort, tokens) => (records) => records.map((r) => (r.type === 'assistant' ? {
  ...r, ...(effort && { effort }),
  message: { ...r.message, model, ...(tokens && { usage: { input_tokens: 2, cache_read_input_tokens: tokens - 1002, cache_creation_input_tokens: 1000, output_tokens: 500 } }) },
} : r));
// A made-up Firstmate home in the lab, with <sid> a worker in its own copy inside it: its gauge record says what its status line shows (a percentage that is not
// tokens over window), and two restarts ended at it.
const supervised = (home, sid) => {
  const lead = path.join(home, 'fm-lead');
  const [first, second] = ['aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000002'];
  fs.mkdirSync(path.join(lead, 'state', 'ctx'), { recursive: true });
  fs.mkdirSync(path.join(lead, 'state', 'rollover'), { recursive: true });
  fs.writeFileSync(path.join(lead, 'state', 'ctx', `${sid}.json`), JSON.stringify({ v: 1, session_id: sid, model: 'claude-sonnet-5-5', percent: 73, window: 1000000, input_tokens: 293000, ts: Math.floor(Date.now() / 1000) }));
  fs.writeFileSync(path.join(lead, 'state', 'rollover', 'audit.log'), [[first, second], [second, sid]]
    .map(([from, to]) => `ts=1 id=crew kind=ship outcome=restarted window=1000000 old_session=${from} new_session=${to} handoff=/made-up detail=made-up\n`).join(''));
  const cwd = path.join(lead, 'state', '.treehouse', 'pool', '1', 'repo');
  return (records) => {
    const last = records.map((r) => r.type).lastIndexOf('user');
    const boundary = { type: 'system', subtype: 'compact_boundary', uuid: 'cccccccc-0000-4000-8000-000000000001', timestamp: records[last].timestamp, content: 'Conversation compacted' };
    return [...records.slice(0, last), boundary, ...records.slice(last)].map((r) => ({ ...r, cwd }));
  };
};
const unanswered = (records) => records.filter((r) => r.type !== 'assistant');

let stopLab = () => {};
(async () => {
  process.env.LAB_FILLERS = '1';
  const { lab, port, page, stop } = await startLab(folder, {});
  stopLab = stop;
  fs.mkdirSync(shots, { recursive: true });
  const claude = (home, project, sid) => path.join(lab.home, home, 'projects', project, `${sid}.jsonl`);
  const FILLER = 'f111e700-0000-4000-8000-000000000000';
  const [crew1, crew2, crew3] = lab.crew;
  const lead = supervised(lab.home, crew1);
  rewrite(claude('.claude', '-lab-crew-1', crew1), (records) => lead(answeredBy('claude-sonnet-5-5', 'xhigh', 293000)(records)));
  rewrite(claude('.claude', '-lab-crew-2', crew2), unanswered);
  rewrite(claude('.claude', '-lab-crew-3', crew3), answeredBy('claude-newfamily-9'));
  rewrite(claude('.claude-personal', '-lab-personal-work', lab.search), answeredBy('claude-opus-5-5', 'high', 186400));
  rewrite(claude('.claude', '-lab-filler-0', FILLER), answeredBy('claude-haiku-4-5-20251001', 'medium', 40000));
  const rollouts = path.join(lab.home, '.codex', 'sessions', '2026', '11', '05');
  const counted = { type: 'token_count', info: { last_token_usage: { input_tokens: 54400 }, model_context_window: 272000 } };
  rewrite(path.join(rollouts, fs.readdirSync(rollouts)[0]), (records) => [records[0], { type: 'turn_context', timestamp: records[0].timestamp, payload: { model: 'gpt-5.6-luna', effort: 'high' } },
    ...records.slice(1), { type: 'event_msg', timestamp: records[records.length - 1].timestamp, payload: counted }]);
  execFileSync('python3', [path.join(lab.repo, 'setup', 'transcript-reader', 'reader.py'), 'rebuild'], { env: { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH }, cwd: lab.repo, stdio: 'ignore', timeout: 180000 });

  const live = `http://localhost:${port}/setup/transcript-reader/out/live/index.html`;
  const open = (u) => { try { axi('open', u); } catch (e) { /* loading */ } };
  const drawn = async () => { for (let i = 0; i < 60; i += 1) { await sleep(500); try { if (ev(`return / · Reader$/.test(document.title) && !!document.getElementById('dock-status') && !document.getElementById('dock').hidden;`)) return true; } catch (e) { /* not yet */ } } return false; };
  // chrome-devtools-axi drops an argument of about 900 characters: a script goes in as pieces and is evaluated in the page.
  const inject = (text) => {
    ev(`window.__code = ''; return true;`);
    for (let i = 0; i < text.length; i += 600) ev(`window.__code += ${JSON.stringify(text.slice(i, i + 600))}; return 1;`);
    ev(`(0, eval)(window.__code); return true;`);
  };
  // The dictation script with a stand-in for Conn, so the row holds EN as it does inside Conn.
  const withDictation = () => {
    ev(`window.webkit = { messageHandlers: { connDictation: { postMessage: () => {} } } }; return true;`);
    inject(dictation);
    ev(`window.__connDictation.event({ e: 'config', lang: 'en', chord: '', synthetic: true }); return true;`);
  };
  const show = async (sid, url = live) => {
    open('about:blank'); open(`${url}#s=${sid}`);
    if (!await drawn()) throw new Error(`the page of ${sid} did not draw`);
    await sleep(1800);  // the first state answer: the pane and its folder
  };
  const chip = () => ev(`const c = document.getElementById('dock-runs'), r = c.getBoundingClientRect(); return { hidden: c.hidden, text: c.hidden ? '' : [...c.children].filter((e) => !e.hidden).map((e) => e.textContent || (e.id === 'dock-runs-sep' ? getComputedStyle(e, '::before').content.slice(1, -1) : '')).join(''), dim: c.classList.contains('dim'), border: getComputedStyle(c).borderTopStyle, opacity: getComputedStyle(c).opacity, h: Math.round(r.height), label: c.getAttribute('aria-label') };`);
  const row = () => ev(`const q = (s) => { const e = document.querySelector(s); if (!e || e.hidden) return null; const r = e.getBoundingClientRect(); return { l: r.left, r: r.right, mid: (r.top + r.bottom) / 2, h: r.height }; }; const s = document.getElementById('dock-status'); return { chip: q('#dock-runs'), lang: q('#conn-dict-lang'), copy: q('#dock-copy'), cut: s.scrollWidth > s.clientWidth, over: document.documentElement.scrollWidth > innerWidth };`);
  const inOrder = (name) => {
    const g = row();
    check(g.chip && g.lang && g.copy && g.chip.r <= g.lang.l && g.lang.r <= g.copy.l && Math.abs(g.chip.mid - g.lang.mid) <= 1.5 && Math.abs(g.chip.mid - g.copy.mid) <= 1.5 && !g.over,
      `${name}: the row reads chip, EN, Copy, on one line, inside the window`, JSON.stringify(g));
  };
  const shot = (name) => axi('screenshot', path.join(shots, `${name}.png`));
  const card = () => ev(`const c = document.getElementById('dock-runs-card'), r = c.getBoundingClientRect(); return { hidden: c.hidden, text: c.hidden ? '' : c.innerText.replace(/\\n+/g, ' | '), inside: r.left >= 0 && r.right <= innerWidth && r.top >= 0 };`);

  for (const [size, viewport] of [['desktop', '1100x700x2'], ['phone', '390x760x2,mobile,touch']]) {
    for (const scheme of ['light', 'dark']) {
      const name = `${size}-${scheme}`;
      const narrow = size === 'phone';
      open('about:blank'); axi('emulate', '--viewport', viewport, '--color-scheme', scheme);
      await show(crew1); withDictation(); await sleep(300);
      let c = chip();
      check(!c.hidden && c.text === (narrow ? 'sonn5.5 · 73%' : 'work · sonn5.5 · xhigh · 73% · ↻ 2') && !c.dim && c.border === 'solid' && c.h <= 22,
        `${name}: a live pane shows ${narrow ? 'the model and the context percentage' : 'account, model, effort, percentage and roll-overs'}`, JSON.stringify(c));
      inOrder(name);
      shot(`${name}-live`);
      // The chip's rules share the page with the message headers': "You" keeps its own colour.
      const who = ev(`const b = document.querySelector('.input.captain .who b'); return { name: getComputedStyle(b).color, line: getComputedStyle(b.parentElement).color };`);
      check(who.name !== who.line, `${name}: the name on your message keeps its own colour`, JSON.stringify(who));
      // A long status line: it is what gets cut; the chip stays whole. Written and measured in one go, as the page repaints its status line from Herdr's state.
      const long = `const s = document.getElementById('dock-status'), c = document.getElementById('dock-runs'); const before = c.getBoundingClientRect().width; s.textContent = 'To leader-conn-with-a-very-long-name · working · 2 photos · sending the message to the pane, which is taking its time';`;
      const g = ev(`${long} return { cut: s.scrollWidth > s.clientWidth, before, after: c.getBoundingClientRect().width, h: c.getBoundingClientRect().height };`);
      check(g.cut && g.after === g.before && g.h <= 22, `${name}: a long status is cut and the chip stays whole`, JSON.stringify(g));
      inOrder(`${name}, long status`);
      ev(`${long} return 1;`);
      shot(`${name}-long-status`);

      if (narrow) ev(`document.getElementById('dock-runs').click(); return true;`);
      else ev(`document.getElementById('dock-runs').dispatchEvent(new PointerEvent('pointerenter', { pointerType: 'mouse' })); return true;`);
      let k = card();
      check(!k.hidden && k.inside && /work \| ~\/\.claude \|/.test(k.text) && /Sonnet 5\.5 \| claude-sonnet-5-5/.test(k.text) && /From the running process in the pane/.test(k.text),
        `${name}: ${narrow ? 'a tap' : 'hover'} opens the card with the folder, the model id and the source, inside the window`, JSON.stringify(k));
      check(/Effort \| xhigh \|/.test(k.text) && /Context \| 73% · 293k tokens \| as Claude's status line shows it \|/.test(k.text) && /Roll-overs \| 2 \| restarts with a handoff note \|/.test(k.text)
        && /Summaries \| 1 \| times it shortened its own history \|/.test(k.text), `${name}: the card has effort, context, roll-overs and summaries`, JSON.stringify(k));
      shot(`${name}-card`);
      ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })); return true;`);
      check(card().hidden, `${name}: Esc closes the card`);

      await show(lab.search); withDictation(); await sleep(300);
      c = chip();
      check(c.text === (narrow ? 'opus5.5 · 186k' : 'personal · opus5.5 · high · 186k'), `${name}: another account, no home: its account, the token count, no roll-over item`, JSON.stringify(c));
      shot(`${name}-second-account`);
      ev(`document.getElementById('dock-runs').click(); return true;`);
      k = card();
      check(k.inside && /Context \| 186k tokens \|/.test(k.text) && !/status line shows/.test(k.text) && !/Roll-overs/.test(k.text) && /Summaries \| 0 \|/.test(k.text), `${name}: its card says the count, and nothing of roll-overs`, JSON.stringify(k));
      shot(`${name}-second-account-card`);
      ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })); return true;`);

      await show(crew2); c = chip();
      check(!c.hidden && c.text === 'work' && !c.dim, `${name}: a session with no reply yet shows the account alone`, JSON.stringify(c));
      shot(`${name}-new-session`);

      await show(crew3); c = chip();
      check(c.text === (narrow ? 'claude-newfamily-9' : 'work · claude-newfamily-9'), `${name}: an unknown model is written as its id, with nothing guessed after it`, JSON.stringify(c));
      shot(`${name}-unknown-model`);

      await show(lab.codex); c = chip();
      check(c.text === (narrow ? 'luna5.6 · 20%' : 'luna5.6 · high · 20%'), `${name}: a Codex session shows its tokens over the window its log records, and no account`, JSON.stringify(c));
      shot(`${name}-codex`);
      ev(`document.getElementById('dock-runs').click(); return true;`);
      k = card();
      check(k.inside && /Context \| 20% · 54k of 272k tokens \| tokens over the window its log records \|/.test(k.text) && !/status line shows/.test(k.text), `${name}: its card says what the percentage is of`, JSON.stringify(k));
      shot(`${name}-codex-card`);
      ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })); return true;`);

      await show(FILLER); withDictation(); await sleep(300);
      c = chip();
      check(!c.hidden && c.text === (narrow ? 'haiku4.5 · 40k' : 'work · haiku4.5 · medium · 40k') && c.dim && c.border === 'dashed' && c.opacity === '0.6' && /Last seen in the session log$/.test(c.label),
        `${name}: no live pane: the last known values, dimmed and dashed`, JSON.stringify(c));
      inOrder(`${name}, no pane`);
      shot(`${name}-no-pane`);
    }
  }

  // The full page (every conversation inside it) has the same chip.
  axi('emulate', '--viewport', '1100x700x2', '--color-scheme', 'light');
  await show(crew1, page);
  check(chip().text === 'work · sonn5.5 · xhigh · 73% · ↻ 2', 'the full page shows the chip too', JSON.stringify(chip()));
  // A turned phone, or a dragged window, redraws it at once.
  axi('emulate', '--viewport', '390x760x2');
  await sleep(600);
  check(chip().text === 'sonn5.5 · 73%', 'narrowing the window leaves the model and the percentage', JSON.stringify(chip()));
  // Just over a phone's width the whole chip is on the row, beside EN and Copy, and what gives way is the status text.
  for (const width of [441, 460, 600]) {
    open('about:blank'); axi('emulate', '--viewport', `${width}x700x2`, '--color-scheme', 'light');
    await show(crew1); withDictation(); await sleep(300);
    check(chip().text === 'work · sonn5.5 · xhigh · 73% · ↻ 2', `${width}px: the whole chip`, JSON.stringify(chip()));
    inOrder(`${width}px`);
    const g = ev(`const s = document.getElementById('dock-status').getBoundingClientRect(), c = document.getElementById('dock-runs').getBoundingClientRect(); return { status: Math.round(s.width), chip: Math.round(c.width) };`);
    check(g.status >= 60, `${width}px: the status line keeps room to be read`, JSON.stringify(g));
    shot(`width-${width}`);
  }
  // A short window (a phone on its side): the card takes the room above the row and scrolls, so its top is never cut off.
  open('about:blank'); axi('emulate', '--viewport', '844x330x2', '--color-scheme', 'light');
  await show(crew1); withDictation(); await sleep(300);
  ev(`document.getElementById('dock-runs').click(); return true;`);
  const short = ev(`const c = document.getElementById('dock-runs-card'); return { top: Math.round(c.getBoundingClientRect().top), seen: c.clientHeight, all: c.scrollHeight };`);
  check(card().inside && short.all > short.seen, '844x330: the card stays inside the window and scrolls', JSON.stringify(short));
  shot('short-window-card');
  ev(`document.getElementById('dock-runs-card').scrollTop = 10000; return true;`);
  shot('short-window-card-scrolled');
  // The status line writes its record after the reply is in the log: that write alone, with no log changing, brings the new number to the open page.
  open('about:blank'); axi('emulate', '--viewport', '1100x700x2', '--color-scheme', 'light');
  await show(crew1);
  const record = path.join(lab.home, 'fm-lead', 'state', 'ctx', `${crew1}.json`);
  const before = chip().text;
  fs.writeFileSync(`${record}.new`, JSON.stringify({ ...JSON.parse(fs.readFileSync(record, 'utf8')), percent: 81, ts: Math.floor(Date.now() / 1000) }));
  fs.renameSync(`${record}.new`, record);
  const asked = Date.now();
  while (chip().text === before && Date.now() - asked < 30000) await sleep(500);
  check(before === 'work · sonn5.5 · xhigh · 73% · ↻ 2' && chip().text === 'work · sonn5.5 · xhigh · 81% · ↻ 2', 'a new record from the status line reaches the open page with no log changing',
    `${JSON.stringify(chip().text)} after ${Math.round((Date.now() - asked) / 100) / 10} s`);
  finish(stop);
})().catch((error) => { process.stdout.write(`FAIL  ${error.stack}\n`); stopLab(); process.exit(1); });
