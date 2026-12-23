#!/usr/bin/env node
'use strict';

// The message bar's session chip in a real browser (chrome-devtools-axi, headless), against a lab copy of the reader on a free port with a fake Herdr (pane_lab.py): The owner's
// reader, Herdr and logs are not touched. By hand, not part of any suite:
//
//   node setup/transcript-reader/e2e/session-chip-check.js <new scratch folder> [screenshots folder]
//
// Each drawn state, at desktop and phone width, light and dark, with the dictation script's EN chip beside it: a live pane, a second account, a session with no reply yet, an
// unknown model, a non-Claude agent, a conversation no pane runs, a long status line, and the card by hover, tap and Esc.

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
const answeredBy = (model) => (records) => records.map((r) => (r.type === 'assistant' ? { ...r, message: { ...r.message, model } } : r));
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
  rewrite(claude('.claude', '-lab-crew-1', crew1), answeredBy('claude-sonnet-5-5'));
  rewrite(claude('.claude', '-lab-crew-2', crew2), unanswered);
  rewrite(claude('.claude', '-lab-crew-3', crew3), answeredBy('claude-newfamily-9'));
  rewrite(claude('.claude-personal', '-lab-personal-work', lab.search), answeredBy('claude-opus-5-5'));
  rewrite(claude('.claude', '-lab-filler-0', FILLER), answeredBy('claude-haiku-4-5-20251001'));
  const rollouts = path.join(lab.home, '.codex', 'sessions', '2026', '11', '05');
  rewrite(path.join(rollouts, fs.readdirSync(rollouts)[0]), (records) => [records[0], { type: 'turn_context', timestamp: records[0].timestamp, payload: { model: 'gpt-5.4-codex' } }, ...records.slice(1)]);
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
      check(!c.hidden && c.text === (narrow ? 'Sonnet 5.5' : 'work · Sonnet 5.5') && !c.dim && c.border === 'solid' && c.h <= 22, `${name}: a live pane shows ${narrow ? 'the model' : 'account and model'}`, JSON.stringify(c));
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
      shot(`${name}-card`);
      ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })); return true;`);
      check(card().hidden, `${name}: Esc closes the card`);

      await show(lab.search); withDictation(); await sleep(300);
      c = chip();
      check(c.text === (narrow ? 'Opus 5.5' : 'personal · Opus 5.5'), `${name}: a session of another account says that account`, JSON.stringify(c));
      shot(`${name}-second-account`);

      await show(crew2); c = chip();
      check(!c.hidden && c.text === 'work' && !c.dim, `${name}: a session with no reply yet shows the account alone`, JSON.stringify(c));
      shot(`${name}-new-session`);

      await show(crew3); c = chip();
      check(c.text === (narrow ? 'claude-newfamily-9' : 'work · claude-newfamily-9'), `${name}: an unknown model is written as its id`, JSON.stringify(c));
      shot(`${name}-unknown-model`);

      await show(lab.codex); c = chip();
      check(c.text === 'gpt-5.4-codex', `${name}: a Codex session shows its model and no account`, JSON.stringify(c));

      await show(FILLER); withDictation(); await sleep(300);
      c = chip();
      check(!c.hidden && c.text === (narrow ? 'Haiku 4.5' : 'work · Haiku 4.5') && c.dim && c.border === 'dashed' && c.opacity === '0.6' && /Last seen in the session log$/.test(c.label),
        `${name}: no live pane: the last known values, dimmed and dashed`, JSON.stringify(c));
      inOrder(`${name}, no pane`);
      shot(`${name}-no-pane`);
    }
  }

  // The full page (every conversation inside it) has the same chip.
  axi('emulate', '--viewport', '1100x700x2', '--color-scheme', 'light');
  await show(crew1, page);
  check(chip().text === 'work · Sonnet 5.5', 'the full page shows the chip too', JSON.stringify(chip()));
  // A turned phone, or a dragged window, redraws it at once.
  axi('emulate', '--viewport', '390x760x2');
  await sleep(600);
  check(chip().text === 'Sonnet 5.5', 'narrowing the window drops the account from the chip', JSON.stringify(chip()));
  finish(stop);
})().catch((error) => { process.stdout.write(`FAIL  ${error.stack}\n`); stopLab(); process.exit(1); });
