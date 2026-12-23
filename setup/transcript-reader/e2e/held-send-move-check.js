#!/usr/bin/env node
'use strict';

// A message held in its 5-second Undo window, or on its way after it, is sent once, with its photo, when the reader moves to another conversation (S4a: Conn's Reader view moves its live page about, and a send must
// never be lost on a move). A real browser (chrome-devtools-axi), a lab copy of the reader on its own port with a fake Herdr whose log shows what it was sent (never a real pane). By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/held-send-move-check.js [scratch folder]
//
// On the lite page (live/index.html), for a text message and for a message with a photo: Send, then within the window move to another conversation in place (an address change, which is what Conn's Reader view does
// while the page says it is busy, and the page's own picker) and wait the window out: the pane got the message once, with the photo's path when it had one. The page says it is busy (`window.__connBusy`, which Conn
// reads before it loads the page for a move) from Send until the pane has the message, through the Undo window AND the upload that follows it (a 9 MB photo, sampled in the page every 25 ms: it never says free before
// the pane has the message), and while a photo waits in the box. The control: loading the page inside the window loses a photo send, which is why Conn moves in place then. A move that loads the page (a Watch column's)
// hands a text send over and is checked by watch-draft-check.js. Conn's own move, with a real upload, is e2e/held-conn.js (Conn's web view, which this browser is not).

const fs = require('fs');
const os = require('os');
const path = require('path');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(os.tmpdir(), 'reader-held-send-move-lab'));
const { check, axi, ev, until, startLab, finish, sleep } = make('reader-held-send-move');
const PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const prompts = (lab) => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/^(?=PROMPT)/m) : []).filter((l) => /^PROMPT/.test(l));
const TYPE = (text) => `const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`;
const BIG = `const bytes = new Uint8Array(9 * 1048576); bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0x0f, 0xa0, 0, 0, 0x0b, 0xb8, 8, 6, 0, 0, 0]); const dt = new DataTransfer(); dt.items.add(new File([bytes], 'big.png', { type: 'image/png' })); document.dispatchEvent(new DragEvent('drop', { dataTransfer: dt, bubbles: true, cancelable: true })); return true;`;
const DROP = `const bytes = Uint8Array.from(atob('${PNG}'), (c) => c.charCodeAt(0)); const dt = new DataTransfer(); dt.items.add(new File([bytes], 'held.png', { type: 'image/png' })); document.dispatchEvent(new DragEvent('drop', { dataTransfer: dt, bubbles: true, cancelable: true })); return true;`;

(async () => {
  const { lab, port, stop } = await startLab(folder);
  const base = `http://localhost:${port}/setup/transcript-reader/out/live/index.html`;
  const [A, B, C] = [lab.crew[0], lab.crew[1], lab.crew[2]];
  const ready = (title) => until(`return { ok: document.title.startsWith('${title} · ') && !!document.getElementById('dock-text') };`, title + ' drawn');
  try {
    axi('open', 'about:blank'); axi('emulate', '--viewport', '1000x900x1');
    for (const [name, photo, move] of [['text', false, 'address'], ['photo', true, 'address'], ['photo', true, 'picker'], ['big photo', true, 'busy-until-sent'], ['photo', true, 'load-during-hold']]) {
      const at = (what) => `${name}, moved by the ${move}: ${what}`;
      axi('open', `${base}#s=${A}`); await ready('crew-1');
      ev(`localStorage.clear(); sessionStorage.clear(); return true;`);
      axi('open', 'about:blank'); axi('open', `${base}#s=${A}`); await ready('crew-1'); await sleep(900);
      const before = prompts(lab).length;
      const words = `held ${name} ${move} ${Date.now()}`;
      ev(TYPE(words));
      if (photo) {
        ev(move === 'busy-until-sent' ? BIG : DROP); await until(`return { ok: document.querySelectorAll('#dock-thumbs .thumb').length === 1 };`, 'the thumbnail');
        // A photo waiting in the box is something a page load would drop: the page says it is busy before anything is sent, and says it is free once the photo is removed.
        if (move === 'address' && name === 'photo') {
          check(ev(`return window.__connBusy();`) === true, at('the page says it is busy while a photo waits in the box (Conn moves in place then)'));
          ev(`document.querySelector('#dock-thumbs .thumb-x').click(); return true;`);
          check(ev(`return window.__connBusy();`) === false, at('and free once the photo is removed'));
          ev(DROP); await until(`return { ok: document.querySelectorAll('#dock-thumbs .thumb').length === 1 };`, 'the thumbnail again');
        }
      }
      // From before Send: the page's answer every 25 ms, to see whether it ever says free before the pane has the message.
      ev(`window.__samples = []; window.__sampler = setInterval(() => window.__samples.push([Date.now(), window.__connBusy()]), 25); return true;`);
      ev(`document.getElementById('dock-send').click(); return true;`);
      await sleep(600);
      const held = ev(`return { busy: typeof window.__connBusy === 'function' ? window.__connBusy() : null };`);
      check(held.busy === true, at('the page says it is busy while a send is held (Conn changes the address in place for a move then)'), JSON.stringify(held));
      check(prompts(lab).length === before, at('nothing is sent while it is held'));
      if (move === 'address' || move === 'busy-until-sent') ev(`location.hash = '#s=${B}'; return true;`);
      else if (move === 'load-during-hold') {
        // A move that loads the page, as Conn's Reader view did before it knew the page was busy: 'load-during-hold' is what moving in place prevents.
        axi('open', `${base}?conn=8#s=${B}`);
      } else ev(`const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find((x) => x.text.endsWith('crew-3')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
      await ready(move === 'picker' ? 'crew-3' : 'crew-2');
      for (let i = 0; i < 60 && prompts(lab).length === before; i++) await sleep(250);
      await sleep(1500);
      const sent = prompts(lab).slice(before);
      if (move === 'busy-until-sent') {
        // The log is written before the send's answer reaches the page, so the page saying free earlier than the log's last write would be a window in which a move could load the page and cancel the send.
        const logWrittenAt = fs.statSync(lab.log).mtimeMs;
        const sampled = ev(`clearInterval(window.__sampler); const s = window.__samples, i = s.findIndex((x) => x[1] === false); return { n: s.length, busyFirst: s.length > 0 && s[0][1] === true, free: i < 0 ? null : s[i][0] };`);
        check(sampled.busyFirst && sampled.free !== null && sampled.free >= logWrittenAt - 5, at('the page never says free before the pane has the message (the Undo window, then the upload)'), `${JSON.stringify(sampled)} logWrittenAt=${logWrittenAt}`);
      }
      if (move === 'load-during-hold') {
        // The control: loading the page inside the window loses a photo send (nothing is sent), which is what waiting for the hold to end prevents.
        check(sent.length === 0, at('(control) the page loaded inside the window loses the photo send: nothing was sent'), String(sent.length));
        continue;
      }
      check(sent.length === 1, at('the pane got the message once, after the window'), String(sent.length));
      check(sent.length === 1 && sent[0].includes(words), at('and it is the words typed'), (sent[0] || '').slice(0, 160).replace(/\n/g, ' '));
      if (photo) check(sent.length === 1 && /held\.png|Attached image|uploads/.test(sent[0]), at('with the photo\'s path'), (sent[0] || '').slice(0, 220).replace(/\n/g, ' '));
      check(ev(`return typeof window.__connBusy === 'function' ? window.__connBusy() : null;`) === false, at('and the page no longer says it is busy'));
    }
  } catch (error) {
    check(false, 'the run finished', error.message);
  }
  finish(stop);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
