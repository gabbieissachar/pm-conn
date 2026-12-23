#!/usr/bin/env node
'use strict';

// What the Send box does when a message does not arrive, in a real browser (chrome-devtools-axi, headless), against a lab copy of the reader on its own port with a fake Herdr
// (nothing is typed into a real pane; the owner's server and reading list are not touched). By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/send-confirm-check.js <scratch folder> [screenshots folder]
//
// The fake Herdr does what Claude Code does with a message it takes: it writes a user record to the pane's session log, rewritten as Claude Code rewrites it (NFC, no invisible
// characters), unless control.json says swallow_prompt (a message the pane takes and never logs: the silent loss), and `herdr agent read` shows the screen control.json gives it.
// It checks:
//   - a delivered message clears its faded copy, and the card never says "not in the log yet"
//   - a delivered message whose letters are decomposed (NFD) clears its faded copy too (the stuck card of 13:16)
//   - a message the log never shows is said not to have arrived, by the session's name, and is back in the box (the silent loss)
//   - a choice prompt on the screen: nothing is typed, no key goes, the words are back in the box
//   - the same words go through once the prompt is gone

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-send-confirm-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-send-confirm-check');

const STATE = `const q = i => document.getElementById(i);
  return { box: q('dock-text').value, readOnly: q('dock-text').readOnly, status: q('dock-status').textContent, bad: q('dock-status').classList.contains('bad'),
    faded: [...document.querySelectorAll('.pending')].map(n => n.innerText.replace(/\\s+/g, ' ').slice(0, 140)) };`;
const type = (text) => ev(`const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const sendNow = async () => {
  ev(`document.getElementById('dock-send').click(); return true;`); await sleep(400);
  ev(`document.getElementById('dock-add').click(); return true;`);
};

// A section of the check: if it cannot finish (a wait that ran out) it fails by itself and the next section still runs, so one run shows every part.
const step = async (name, run) => { try { await run(); } catch (error) { check(false, name + ': the section ran to its end', String(error.message || error).slice(0, 240)); } };

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, log: serverLog, stop } = await startLab(folder);
  const control = (value) => fs.writeFileSync(path.join(folder, 'control.json'), JSON.stringify(value));
  const herdrLog = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split('\n').filter(Boolean) : []);
  const count = (verb) => herdrLog().filter((line) => line.startsWith(verb)).length;
  let s;
  let prompts = 0;
  try {
    control({ delay_ms: 30 });
    await openPage(page, '1000x900x1');
    pick('cp-calendar-search'); await sleep(900);
    s = ev(STATE);
    check(/To cp-calendar-search/.test(s.status) && s.box === '', 'the box is empty and aims at the picked pane', s.status);

    // ---- a message the log takes: the faded copy says so, then goes
    await step('a delivered message', async () => {
      type('Please read the second table');
      await sendNow();
      const seen = [];
      for (let i = 0; i < 80; i++) { await sleep(250); s = ev(STATE); seen.push(...s.faded); if (!s.faded.length && i > 4) break; }
      check(count('PROMPT') === 1, 'the pane was sent the message once', String(count('PROMPT')));
      check(!seen.some((t) => /not in the log yet/.test(t)), 'the faded copy never reads "not in the log yet"', [...new Set(seen)].join(' | '));
      check(s.faded.length === 0 && s.box === '', 'the faded copy goes once the conversation shows the message, and the box stays empty', JSON.stringify(s));
      axi('screenshot', path.join(shots, 'confirm-1-delivered.png'));
    });

    // ---- a delivered message whose letters are in pieces (as pasted from a chat app): Claude Code logs it composed, and the copy must still go
    await step('a message with decomposed letters', async () => {
      const pieces = 'Thông tin mới cho dự án: mã mới trong dự án, chưa có thay đổi nào, sẽ gửi sau'.normalize('NFD');
      type(pieces);
      await sendNow();
      let cleared = false;
      const shown = [];
      for (let i = 0; i < 100; i++) { await sleep(250); s = ev(STATE); shown.push(...s.faded); if (!s.faded.length && i > 4) { cleared = true; break; } }
      check(cleared, 'the faded copy of a message with decomposed letters goes once the conversation has it', cleared ? '' : [...new Set(shown)].join(' | '));
      axi('screenshot', path.join(shots, 'confirm-2-decomposed.png'));
    });

    // ---- the silent loss: the pane takes the message and the log never shows it
    await step('the silent loss', async () => {
      control({ delay_ms: 30, swallow_prompt: true });
      type('This one is lost in the pane');
      await sendNow();
      await until(`const t = document.getElementById('dock-status').textContent; return { ok: /did not take/.test(t), t };`, 'the page to say the message did not arrive', 30000);
      s = ev(STATE);
      check(/^cp-calendar-search did not take that message\. It is back in your box/.test(s.status) && s.bad, 'the status names the session and says the words are back in the box, as a fault', s.status);
      check(s.box === 'This one is lost in the pane' && !s.readOnly, 'the words are back in the unlocked box', JSON.stringify({ box: s.box, readOnly: s.readOnly }));
      check(!s.faded.some((t) => /lost in the pane/.test(t)), 'and no faded copy waits for a log line that will not come', s.faded.join(' | '));
      check(/nothing in its log after 10 s; the screen before it: \[/.test(fs.readFileSync(serverLog, 'utf8')), 'the server log keeps the pane\'s screen from before the send');
      axi('screenshot', path.join(shots, 'confirm-3-lost.png'));
    });

    // ---- a choice prompt on the screen: nothing is typed, and no key goes
    await step('a choice prompt on screen', async () => {
      control({ delay_ms: 30, screen: ['', '  Teach auto mode about your environment?', '', '  ❯ 1. Yes', '    2. Not now', '', '  Enter to confirm · Esc to cancel'] });
      // The words are back in the box from the section before; if that did not happen they are typed again.
      if (ev(STATE).box === '') type('This one is lost in the pane');
      const keys = count('KEYS');
      prompts = count('PROMPT');
      await sendNow();
      await until(`const t = document.getElementById('dock-status').textContent; return { ok: /waiting at a permission prompt or question/.test(t), t };`, 'the page to refuse the send', 30000);
      s = ev(STATE);
      check(/nothing was sent/.test(s.status) && s.bad, 'the status says the agent waits at a question and nothing was sent', s.status);
      check(s.box === 'This one is lost in the pane', 'the words are back in the box', s.box);
      check(count('KEYS') === keys && count('PROMPT') === prompts, 'no clearing key and no prompt reached the pane', JSON.stringify({ keys: count('KEYS') - keys, prompts: count('PROMPT') - prompts }));
      axi('screenshot', path.join(shots, 'confirm-4-choice-prompt.png'));
    });

    // ---- the prompt answered: the same words go and arrive
    await step('the prompt answered', async () => {
      control({ delay_ms: 30 });
      await sendNow();
      for (let i = 0; i < 80; i++) { await sleep(250); s = ev(STATE); if (!s.faded.length && s.box === '' && i > 4) break; }
      check(count('PROMPT') === prompts + 1 && s.box === '' && !s.faded.length, 'with the prompt gone the same words are sent once and arrive', JSON.stringify({ prompts: count('PROMPT') - prompts, box: s.box, faded: s.faded }));
    });
  } catch (error) {
    check(false, 'the check ran to the end', String(error.message || error).slice(0, 300));
  }
  finish(stop);
})();
