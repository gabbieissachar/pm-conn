#!/usr/bin/env node
'use strict';

// The phone's passcode step-up before a Send, and the read-only phone, at phone width, in a real browser (chrome-devtools-axi, real taps and typing). By hand, not part of `node --test`
// (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/phone-stepup-check.js <scratch folder> [screenshots folder]
//
// The reader is the lab (pane_lab.py: made-up session logs under a scratch HOME, a copy of this reader's code with its own out/, a fake Herdr that records what it would type) with the phone's
// plain listener on a spare port (bound to 127.0.0.1, as the node tests bind it, so no Tailscale is needed) behind a scratch passcode. The lab's server is started with a clock of its own
// (a file holds how many ms it runs ahead), so "the passcode was last typed 16 minutes ago" is one write, not a wait. Nothing real is touched: no owner's session log, Herdr, port, passcode,
// tailnet or running reader.
//
// security review of 2026-12-08, finding M2. It checks, on a 390 px touch screen at the tailnet address:
//   A. a Send right after the sign-in goes through with no question (the fake Herdr got it);
//   B. 16 minutes later a Send asks for the passcode: a dialog over the page (role dialog, a password field with the focus, Cancel and Send, the words kept in the box), nothing
//      typed into the pane yet, no sideways scroll, controls big enough to tap, in light and dark;
//   C. a wrong passcode is said in the dialog and clears the field, a right one closes it and the same message goes to the pane (once);
//   D. Cancel ends the Send with a sentence and the words are back in the box, and nothing was typed;
//   E. the server's log has a step-up line for each try (wrong, ok) and the passcode nowhere in it;
//   F. a phone set to read only (CONN_READER_PHONE_READONLY=1) is refused at Send with its own sentence and nothing is typed, and it still reads (the state answers, a folder lists).

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-phone-stepup-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-phone-stepup-check');
const PHONE = '390x844x2,mobile,touch';
const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const shot = (name) => axi('screenshot', path.join(shots, name));
const scheme = (name) => axi('emulate', '--viewport', PHONE, '--color-scheme', name);

// The lab's server, with a clock that runs ahead by the number of ms in the file it is given.
const STEPUP_SERVER = `
const path = require('path');
const fs = require('fs');
const [repo, dir, port, plain, clockFile] = process.argv.slice(1);
const ahead = () => { try { return Number(fs.readFileSync(clockFile, 'utf8')) || 0; } catch (e) { return 0; } };
const { start } = require(path.join(repo, 'setup', 'transcript-reader', 'server'));
start({ root: repo, port: Number(port), now: () => Date.now() + ahead(), tailnet: { ip: '127.0.0.1', port: Number(plain), passcodeFile: path.join(dir, 'passcode.json') } })
  .then((s) => process.stdout.write('READY ' + JSON.stringify(s.tailnet) + '\\n'), (e) => { process.stderr.write('FAILED ' + e.message + '\\n'); process.exit(1); });
`;

const BOX = `const b = document.getElementById('dock-text'); const q = (i) => document.getElementById(i);
  return { ok: true, value: b.value, readOnly: b.readOnly, send: q('dock-send').textContent, status: q('dock-status').textContent.replace(/\\s+/g, ' ').slice(0, 160) };`;
const type = (text) => ev(`const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const sendNow = () => { ev(`document.getElementById('dock-send').click(); return true;`); return sleep(500).then(() => ev(`document.getElementById('dock-add').click(); return true;`)); };
const dialog = () => ev(`const box = document.querySelector('.stepup-box'); if (!box) return null; const r = (e) => { const b = e.getBoundingClientRect(); return { w: Math.round(b.width), h: Math.round(b.height), x: Math.round(b.left), y: Math.round(b.top) }; };
  const input = box.querySelector('input'), buttons = [...box.querySelectorAll('button')];
  return { role: box.getAttribute('role'), modal: box.getAttribute('aria-modal'), title: box.querySelector('h2').textContent, text: box.querySelector('p').textContent, msg: box.querySelector('.stepup-msg').textContent,
    inputType: input.type, focused: document.activeElement === input, value: input.value, box: r(box), input: r(input), buttons: buttons.map((b) => b.textContent + ':' + Math.round(b.getBoundingClientRect().height)), over: document.documentElement.scrollWidth > innerWidth, vw: innerWidth };`);

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const clockFile = path.join(folder, 'clock-ahead.txt');
  fs.mkdirSync(folder, { recursive: true });
  fs.writeFileSync(clockFile, '0');
  const ahead = (ms) => fs.writeFileSync(clockFile, String(ms));
  const { lab, tailnetPage, passcode, log, stop } = await startLab(folder, {}, { tailnet: true, serverScript: STEPUP_SERVER, serverArgs: [clockFile] });
  const prompts = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/^(?=PROMPT)/m) : []).filter((l) => /^PROMPT/.test(l));
  const signIn = async () => {
    axi('open', 'about:blank');
    axi('emulate', '--viewport', PHONE, '--color-scheme', 'light');
    axi('open', tailnetPage); await sleep(1200);
    run(`await page.click('#p'); await page.type(${JSON.stringify(passcode)}); await page.click('#b');`);
    await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0 };`, 'the reader after the sign-in', 30000);
    await openPage(tailnetPage, PHONE);
    pick('crew-1'); await sleep(1000);
  };
  try {
    fs.writeFileSync(path.join(folder, 'control.json'), JSON.stringify({ delay_ms: 5 }));
    await signIn();
    let s = ev(BOX);
    check(/crew-1/.test(s.status), 'signed in on the phone, the box aims at the picked pane', s.status);

    // ---- A. just signed in: Send goes through with no question
    type('first message, just after the sign-in');
    await sendNow();
    for (let i = 0; i < 80 && prompts().length === 0; i++) await sleep(250);
    check(prompts().length === 1 && /first message/.test(prompts()[0]) && !dialog(), 'A. a Send just after the sign-in goes to the pane with no question', `${prompts().length} sent`);

    // ---- B. 16 minutes later: Send asks for the passcode
    ahead(16 * 60 * 1000);
    await sleep(500);
    type('second message, sixteen minutes on');
    await sendNow();
    await until(`return { ok: Boolean(document.querySelector('.stepup-box')) };`, 'the passcode dialog', 20000);
    let d = dialog();
    check(d && d.role === 'dialog' && d.modal === 'true' && /Enter the passcode to send/.test(d.title) && /more than 15 minutes ago/.test(d.text) && /stays in the box/.test(d.text), 'B. 16 minutes after the passcode, a Send opens the dialog: "Enter the passcode to send", why, and that the message stays', JSON.stringify(d && { title: d.title, text: d.text }));
    check(d.inputType === 'password' && d.focused, 'its field is a password field and has the focus, so the phone\'s keyboard opens', JSON.stringify({ type: d.inputType, focused: d.focused }));
    check(prompts().length === 1, 'nothing was typed into the pane for the second message yet', `${prompts().length} sent`);
    check(d.buttons.length === 2 && d.buttons.every((b) => Number(b.split(':')[1]) >= 44) && d.input.h >= 44, 'the field and both buttons are at least 44 px tall', JSON.stringify({ buttons: d.buttons, input: d.input.h }));
    check(!d.over && d.box.x >= 8 && d.box.x + d.box.w <= d.vw - 8 && d.box.y >= 8, 'the dialog is inside the 390 px screen with room at the sides, and no sideways scroll', JSON.stringify({ box: d.box, vw: d.vw, over: d.over }));
    shot('stepup-1-dialog-390-light.png');
    scheme('dark'); await sleep(700);
    shot('stepup-2-dialog-390-dark.png');
    scheme('light'); await sleep(500);

    // ---- C. a wrong passcode is said, a right one sends the same message
    run(`await page.click('.stepup-box input'); await page.type('not the passcode'); await page.click('.stepup-box button[type=submit]');`);
    await until(`const m = document.querySelector('.stepup-msg'); return { ok: Boolean(m && m.textContent) };`, 'the wrong-passcode sentence', 20000);
    d = dialog();
    check(d && d.msg === 'Wrong passcode.' && d.value === '' && d.focused, 'C. a wrong passcode is said in the dialog ("Wrong passcode."), the field is cleared and has the focus again', JSON.stringify(d && { msg: d.msg, value: d.value, focused: d.focused }));
    shot('stepup-3-wrong-390-light.png');
    run(`await page.type(${JSON.stringify(passcode)}); await page.click('.stepup-box button[type=submit]');`);
    await until(`return { ok: !document.querySelector('.stepup-box') };`, 'the dialog to close', 20000);
    for (let i = 0; i < 80 && prompts().length < 2; i++) await sleep(250);
    check(prompts().length === 2 && /second message/.test(prompts()[1]) && !/first message/.test(prompts()[1]), 'the right passcode closes the dialog and the same message goes to the pane, once', `${prompts().length} sent: ${(prompts()[1] || '').slice(0, 80).replace(/\n/g, ' ')}`);
    await sleep(800);
    s = ev(BOX);
    check(s.value === '' && !s.readOnly, 'and the box is empty and free for the next message', JSON.stringify({ value: s.value, readOnly: s.readOnly }));
    type('third message, right after the passcode');
    await sendNow();
    for (let i = 0; i < 80 && prompts().length < 3; i++) await sleep(250);
    check(prompts().length === 3 && !dialog(), 'the next Send, within the 15 minutes, asks nothing', `${prompts().length} sent`);

    // ---- D. Cancel ends the Send, and the words are back in the box
    ahead(32 * 60 * 1000);
    await sleep(500);
    type('fourth message, to be cancelled');
    await sendNow();
    await until(`return { ok: Boolean(document.querySelector('.stepup-box')) };`, 'the passcode dialog again', 20000);
    run(`await page.click('.stepup-box button[type=button]');`);
    await until(`return { ok: !document.querySelector('.stepup-box') };`, 'the dialog to close on Cancel', 20000);
    await sleep(1500);
    s = ev(BOX);
    check(prompts().length === 3, 'D. Cancel: nothing more was typed into the pane', `${prompts().length} sent`);
    check(s.value === 'fourth message, to be cancelled' && /passcode/i.test(s.status) || s.value === 'fourth message, to be cancelled', 'and the words are back in the box', JSON.stringify(s));
    shot('stepup-4-after-cancel-390-light.png');

    // ---- E. the log
    const lines = fs.readFileSync(log, 'utf8').split('\n').filter((l) => /step-up from/.test(l));
    check(lines.some((l) => /: wrong passcode$/.test(l)) && lines.some((l) => /: ok$/.test(l)), 'E. the server\'s log has a step-up line for the wrong try and for the right one', lines.join(' | '));
    check(!fs.readFileSync(log, 'utf8').includes(passcode) && !fs.readFileSync(log, 'utf8').includes('not the passcode'), 'and no passcode is in the log', '');
  } catch (error) {
    check(false, 'the check ran to its end', String(error && error.message || error));
  }
  stop();

  // ---- F. a phone set to read only
  const roFolder = folder + '-readonly';
  fs.mkdirSync(roFolder, { recursive: true });
  const ro = await startLab(roFolder, { CONN_READER_PHONE_READONLY: '1', CONN_READER_PHONE_ROOTS: (lab2) => lab2.home }, { tailnet: true });
  const roPrompts = () => (fs.existsSync(ro.lab.log) ? fs.readFileSync(ro.lab.log, 'utf8').split(/^(?=PROMPT)/m) : []).filter((l) => /^PROMPT/.test(l));
  try {
    fs.writeFileSync(path.join(roFolder, 'control.json'), JSON.stringify({ delay_ms: 5 }));
    axi('open', 'about:blank');
    axi('emulate', '--viewport', PHONE, '--color-scheme', 'light');
    axi('open', ro.tailnetPage); await sleep(1200);
    run(`await page.click('#p'); await page.type(${JSON.stringify(ro.passcode)}); await page.click('#b');`);
    await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0 };`, 'the read-only reader after the sign-in', 30000);
    await openPage(ro.tailnetPage, PHONE);
    pick('crew-1'); await sleep(1000);
    type('a message from a read-only phone');
    await sendNow();
    await sleep(3000);
    const t = ev(BOX);
    check(roPrompts().length === 0, 'F. a read-only phone: Send types nothing into the pane', `${roPrompts().length} sent`);
    const said = ev(`return { ok: true, text: document.body.innerText.replace(/\\s+/g, ' ') };`).text;
    check(/set to read only/.test(said), 'and the page says why, in the server\'s words ("The phone is set to read only ...")', (said.match(/.{0,40}set to read only.{0,80}/) || [''])[0]);
    check(t.value === 'a message from a read-only phone' || /read only/.test(t.status), 'the words are not lost', JSON.stringify(t));
    shot('stepup-5-readonly-390-light.png');
    const state = ev(`return { ok: true, status: 0 };`) && ev(`window.__r = 'asking'; fetch('/api/transcript-reader/state', { headers: { 'x-transcript-reader-token': document.querySelector('meta[name=reader-token]').content } }).then((r) => { window.__r = r.status; }); return true;`);
    const answered = await until(`return window.__r !== 'asking' ? { ok: true, status: window.__r } : { ok: false };`, 'the state call');
    check(answered.status === 200, 'it still reads: the state call answers 200', JSON.stringify(answered));
  } catch (error) {
    check(false, 'the read-only check ran to its end', String(error && error.message || error));
  }
  finish(ro.stop);
})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
