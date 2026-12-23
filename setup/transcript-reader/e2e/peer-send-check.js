#!/usr/bin/env node
'use strict';

// Send and files across two machines, in a real headless browser (chrome-devtools-axi). By hand, not part of `node --test` (it needs chrome-devtools-axi):
//
//   node setup/transcript-reader/e2e/peer-send-check.js [screenshots folder]
//
// Slice S3 of the multi-machine plan. It builds two labs with setup/node/lab.js and starts two nodes with node.sh: "sigma" (a shared machine: the peer lane on its own socket, a fake Herdr that
// records what it is typed) and "mac" (a private machine whose link to sigma goes through a relay that can be cut). Every server is on a unix socket; the browser reaches the Mac node through a
// loopback bridge on the lab's own port (never 8768, 8767, 8443 or 4387). Nothing real is read or typed: made-up transcripts in a lab home and a fake Herdr on each machine (the log of each says
// what was typed into its pane). In the page the Mac's browser opens it checks: a tool step of sigma's conversation shows its full output; a message typed in the page lands in sigma's pane once; a file sigma's conversation names opens sigma's file
// and carries no data-path; the link cut after the request reached sigma gives "Not confirmed" with Retry, and Retry types nothing again; sigma down turns Send off with the reason; a star of
// sigma's session is kept on sigma, and so is a hide of its reply. It also checks that a message sigma's log took as an answer, or never took, is said so.

const fs = require('fs');
const { spawn } = require('child_process');
const path = require('path');
const axiLib = require('./axi');
const { makeLab } = require('../../node/lab');
const { cuttableLink } = require('../peernode');

const shots = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'peer-send-shots'));
fs.mkdirSync(shots, { recursive: true });
const { check, axi, ev, until, sleep, results } = axiLib.make('mm-s3-peer-send-check');

const MAC_ID = 'dddddddd-4444-4444-8444-444444444444';
const SIGMA_ID = 'eeeeeeee-5555-4555-8555-555555555555';

const BRIDGE = `const net = require('net'); const [port, socket] = process.argv.slice(1);
net.createServer((c) => { const u = net.connect(socket); c.pipe(u); u.pipe(c); const e = () => { c.destroy(); u.destroy(); }; c.on('error', e); u.on('error', e); c.on('close', e); u.on('close', e); })
  .listen(Number(port), '127.0.0.1', () => process.stdout.write('READY\\n'));`;
async function bridge(port, socket) {
  const child = spawn(process.execPath, ['-e', BRIDGE, String(port), socket], { stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((resolve, reject) => { child.stdout.once('data', resolve); child.once('exit', () => reject(new Error('the bridge did not start'))); });
  return { close: () => child.kill() };
}
const typed = (lab) => (fs.existsSync(lab.env.FAKE_HERDR_LOG) ? fs.readFileSync(lab.env.FAKE_HERDR_LOG, 'utf8').split('\n').filter((l) => l.startsWith('PROMPT ')).map((l) => l.slice(7)) : []);
const hhmm = '\\d\\d:\\d\\d';

(async () => {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1', session: { id: SIGMA_ID } });
  const mac = await makeLab({ tier: 'private', id: 'mac', label: 'The Mac', session: { id: MAC_ID, user: 'hello from the mac', reply: 'The reply on the mac.' } });
  const cleanup = [];
  let tcp = null;
  const stop = () => { try { axi('stop'); } catch { /* not running */ } try { mac.stop(); } catch { /* gone */ } try { sigma.stop(); } catch { /* gone */ } if (tcp) tcp.close(); for (const fn of cleanup) { try { fn(); } catch { /* gone */ } } };
  try {
    fs.mkdirSync(path.join(sigma.home, 'notes'), { recursive: true });
    fs.writeFileSync(path.join(sigma.home, 'notes', 'plan.md'), '# The plan on sigma\n\nSigma wrote this file.\n');
    const planPath = path.join(fs.realpathSync(sigma.home), 'notes', 'plan.md');
    fs.writeFileSync(path.join(sigma.home, '.claude', 'projects', '-lab-alpha', SIGMA_ID + '.jsonl'), [
      { type: 'user', message: { role: 'user', content: 'Where is the plan?' }, timestamp: '2026-12-07T10:00:00.000Z', sessionId: SIGMA_ID, cwd: '/lab/alpha', uuid: 'peer-send-u1' },
      { type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'toolu_1', name: 'Bash', input: { command: 'cat notes/plan.md', description: 'Show the plan' } }] }, timestamp: '2026-12-07T10:00:02.000Z', sessionId: SIGMA_ID, cwd: '/lab/alpha', uuid: 'peer-send-a0' },
      { type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'the output only sigma holds' }] }, timestamp: '2026-12-07T10:00:03.000Z', sessionId: SIGMA_ID, cwd: '/lab/alpha', uuid: 'peer-send-u2' },
      { type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: `The plan is in ${planPath} on this machine.` }] }, timestamp: '2026-12-07T10:00:05.000Z', sessionId: SIGMA_ID, cwd: '/lab/alpha', uuid: 'peer-send-a1' },
    ].map((line) => JSON.stringify(line)).join('\n') + '\n');
    for (const lab of [sigma, mac]) { const built = lab.build(); if (built.status !== 0) throw new Error('build failed: ' + built.stdout + built.stderr); }
    const relay = await cuttableLink({ after: (fn) => cleanup.push(fn) }, sigma.peerSocket);
    mac.setLinks([{ id: 'sigma', label: 'sigma-1', tier: 'shared', socket: relay.socket }]);
    for (const lab of [sigma, mac]) { const started = lab.run('setup/node/node.sh', 'start'); if (started.status !== 0) throw new Error('start failed: ' + started.stdout + started.stderr); }
    tcp = await bridge(mac.readerPort, mac.readerSocket);
    const page = `http://localhost:${mac.readerPort}/setup/transcript-reader/out/live/index.html`;
    const shot = (name) => axi('screenshot', path.join(shots, name));
    const dock = () => ev(`const s = document.getElementById('dock-send'), t = document.getElementById('dock-status'), r = document.getElementById('dock-retry'); return { send: s && s.textContent, disabled: s && s.disabled, status: t && t.textContent, retry: r && !r.hidden, box: document.getElementById('dock-text').value };`);
    const type = (text) => ev(`const b = document.getElementById('dock-text'); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    const press = (id) => ev(`document.getElementById('${id}').click(); return true;`);

    axi('open', 'about:blank');
    axi('emulate', '--viewport', '1100x900x1');
    axi('open', page + `#s=${SIGMA_ID}`);
    await until(`return { ok: document.getElementById('main') && document.getElementById('main').innerText.includes('The plan is in') };`, 'the conversation of sigma to be drawn', 40000);
    await sleep(1500);

    // ---- the output of a tool step of sigma's conversation: asked of sigma when the step opens
    ev(`document.querySelector('#main .steps-row').click(); return true;`);
    await sleep(300);
    ev(`document.querySelector('#main .step').click(); return true;`);
    await until(`const s = document.querySelector('.step-sheet'); return { ok: Boolean(s) && !s.hidden && s.innerText.includes('the output only sigma holds'), text: s && s.innerText };`, 'the output of sigma\'s step', 20000);
    check(true, 'a step of sigma\'s conversation opens with its full output, from sigma');
    shot('00-sigma-step-output.png');
    ev(`document.querySelector('.step-sheet [data-act=close]').click(); return true;`);
    // ---- a hide of sigma's reply is kept on sigma, and Show again takes it off there
    const hiddenOn = (lab) => { const file = path.join(lab.home, '.config', 'conn-transcript-reader', 'hidden.json'); return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')).hidden.map((h) => h.key) : []; };
    const planReply = `[...document.querySelectorAll('#main .reply')].find((e) => e.innerText.includes('The plan is in'))`;
    ev(`${planReply}.querySelector('.hide-msg').click(); return true;`);
    await until(`return { ok: !(${planReply}) };`, 'sigma\'s reply to be hidden', 20000);
    await sleep(1500);
    check(hiddenOn(sigma).length === 1 && hiddenOn(sigma)[0].endsWith(':reply') && hiddenOn(mac).length === 0, 'a hide of sigma\'s reply is kept on sigma and not in the Mac\'s own file', JSON.stringify({ sigma: hiddenOn(sigma), mac: hiddenOn(mac) }));
    shot('00-sigma-reply-hidden.png');
    ev(`document.getElementById('hidden-toggle').click(); return true;`);
    await until(`const c = ${planReply}; const b = c && c.querySelector('.hide-msg'); return { ok: Boolean(b) && b.textContent === 'Show again', label: b && b.textContent };`, 'the hidden reply to be shown in place', 20000);
    shot('00b-sigma-reply-shown-as-hidden.png');
    ev(`${planReply}.querySelector('.hide-msg').click(); return true;`);
    await sleep(1500);
    check(hiddenOn(sigma).length === 0, 'Show again takes the mark off on sigma', JSON.stringify(hiddenOn(sigma)));
    ev(`document.getElementById('hidden-toggle').click(); return true;`);
    await sleep(500);

    // ---- Send to sigma's pane, once
    const before = dock();
    check(/^To alpha/.test(before.status || '') && before.disabled === true, 'Send is on for sigma\'s session while it answers: the bar says "To alpha" and waits for words', JSON.stringify(before));
    type('hello sigma from the Mac page');
    await sleep(300);
    check(dock().disabled === false, 'with words typed Send is enabled', JSON.stringify(dock()));
    press('dock-send');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: /Sending in \\d s/.test(t), t };`, 'the Undo window', 8000);
    shot('01-send-held-for-undo.png');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: /^Sent to alpha at ${hhmm}\\.$/.test(t), t };`, 'the message to be sent', 30000);
    check(JSON.stringify(typed(sigma)) === JSON.stringify(['hello sigma from the Mac page']), 'the message was typed into sigma\'s pane exactly once', JSON.stringify(typed(sigma)));
    check(typed(mac).length === 0, 'and nothing was typed into a pane of the Mac', JSON.stringify(typed(mac)));
    const faded = ev(`return document.getElementById('main').innerText.includes('hello sigma from the Mac page');`);
    check(faded === true, 'the message shows in the conversation while the log catches up', '');
    shot('02-sent-to-sigma.png');

    // ---- the file sigma's conversation names: a link bound to sigma, no data-path, opens sigma's file
    const ref = ev(`const a = document.querySelector('#main a.file-ref'); return a ? { path: a.getAttribute('data-path'), machine: a.getAttribute('data-machine'), remote: a.getAttribute('data-remote-path'), href: a.getAttribute('href') } : null;`);
    check(ref && ref.path === null && ref.machine === 'sigma' && ref.remote === planPath && /^#s=eeeeeeee-5555-4555-8555-555555555555&d=sigma\.[0-9a-f]{10}$/.test(ref.href), 'the path sigma\'s reply names is linked to sigma\'s Documents view, carries data-machine and data-remote-path, and no data-path (no host can open a file of this Mac for it)', JSON.stringify(ref));
    ev(`document.querySelector('#main a.file-ref').click(); return true;`);
    await until(`return { ok: document.getElementById('main').innerText.includes('Sigma wrote this file.') };`, 'sigma\'s file to be shown', 20000);
    check(true, 'a click opens sigma\'s file in the Documents view: its text is sigma\'s');
    const where = ev(`return [...document.querySelectorAll('.summary')].map((e) => e.textContent).find((t) => t.includes('plan.md')) || '';`);
    check(where.startsWith('~/notes/plan.md · changed '), 'the line under the title says the file\'s folder as it is, with no "…/" when no folder was left out', where);
    const editor = ev(`return document.querySelectorAll('button.file-ref[data-path]').length;`);
    check(editor === 0, 'a file of sigma has no "Open in editor" button (no editor here for a file there)', String(editor));
    shot('03-sigma-file-in-the-documents-view.png');
    // Files > Folder follows the file to its machine, lists that machine's folder, and a switcher chooses the machine whose folders are shown
    ev(`document.querySelector('.fp-view button[data-view=folder]').click(); return true;`);
    await until(`const s = document.querySelector('.bmachine'); const names = [...document.querySelectorAll('.bbody .frow .nm')].map(e => e.textContent); return { ok: Boolean(s) && names.includes('plan.md'), value: s && s.value, names };`, 'the folder of sigma\'s file to be listed', 20000);
    const folder = ev(`const s = document.querySelector('.bmachine'); return { value: s.value, options: [...s.options].map(o => o.text), where: document.querySelector('.bpath-text').title };`);
    check(folder.value === 'sigma' && folder.options.length === 2 && folder.where === path.dirname(planPath), 'the Folder view shows sigma\'s folder of the file, with a switcher at sigma-1', JSON.stringify(folder));
    shot('03b-sigma-folder-with-machine-switcher.png');
    ev(`const s = document.querySelector('.bmachine'); s.value = ''; s.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
    await until(`const w = document.querySelector('.bpath-text'); return { ok: Boolean(w) && w.title === ${JSON.stringify(fs.realpathSync(mac.home))}, title: w && w.title };`, 'the Mac\'s home to be listed', 20000);
    check(true, 'choosing this machine in the switcher lists this machine\'s home, never sigma\'s');
    shot('03c-the-macs-home-in-the-folder-view.png');
    ev(`const s = document.querySelector('.bmachine'); s.value = 'sigma'; s.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
    await until(`const w = document.querySelector('.bpath-text'); return { ok: Boolean(w) && w.title === ${JSON.stringify(fs.realpathSync(sigma.home))}, title: w && w.title };`, 'sigma\'s home to be listed', 20000);
    check(true, 'and sigma-1 again lists sigma\'s home');
    axi('open', page + `#s=${SIGMA_ID}`);
    await until(`return { ok: document.getElementById('main') && document.getElementById('main').innerText.includes('The plan is in') };`, 'the conversation again', 30000);

    // ---- the link cut after the request reached sigma: not confirmed, Retry, the same message once
    relay.cutAfterRequest();
    type('second message, link cut');
    press('dock-send');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: /^Not confirmed: sigma-1 did not answer\\. It may have been sent\\.$/.test(t), t };`, 'the not-confirmed line', 40000);
    const unconfirmed = dock();
    check(unconfirmed.retry === true && unconfirmed.box === 'second message, link cut', 'the line says it may have been sent, offers Retry, and the message is back in the box', JSON.stringify(unconfirmed));
    shot('04-not-confirmed-with-retry.png');
    check(typed(sigma).length === 2 && typed(sigma)[1] === 'second message, link cut', 'sigma did type it (the outcome the page could not know)', JSON.stringify(typed(sigma)));
    relay.mend();
    await until(`const l = document.querySelector('#machines .m-line'); return { ok: Boolean(l && /^sigma-1 · up/.test(l.textContent)), line: l && l.textContent };`, 'the link to come back', 60000);
    await sleep(500);
    press('dock-retry');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: /^Already sent at ${hhmm}: the first try reached sigma-1\\. Nothing was typed again\\.$/.test(t), t };`, 'the already-sent line', 30000);
    check(typed(sigma).length === 2, 'the retry typed nothing: each message is in the pane once', JSON.stringify(typed(sigma)));
    shot('05-retry-already-sent.png');

    // ---- what sigma's session log showed of a message is said as for a pane of this machine: the answer to a question, and a message the agent never took
    const takes = sigma.env.FAKE_HERDR_LOG + '.takes';
    fs.writeFileSync(takes, 'answer');
    type('green please');
    await sleep(300);
    press('dock-send');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: /^Sent to alpha at ${hhmm}, as the answer to its question\\.$/.test(t), t };`, 'the answered-a-question line', 40000);
    check(true, 'a message sigma\'s log took as the answer to a question is said so');
    shot('05b-sent-as-an-answer.png');
    fs.writeFileSync(takes, 'nothing');
    type('is anyone there');
    await sleep(300);
    press('dock-send');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: t === 'alpha did not take that message. It is back in your box: check the pane before you send it again.', t };`, 'the not-delivered line', 60000);
    const lost = dock();
    check(lost.retry === false && lost.box === 'is anyone there', 'a message sigma\'s agent never took is said to be lost and is back in the box, with no Retry (the next Send is a new message)', JSON.stringify(lost));
    shot('05c-not-delivered.png');
    fs.unlinkSync(takes);
    press('dock-send');
    await until(`const t = document.getElementById('dock-status').textContent; return { ok: /^Sent to alpha at ${hhmm}\\.$/.test(t), t };`, 'the message sent again', 40000);
    check(typed(sigma).length === 5, 'sending it again after that types it again, once', JSON.stringify(typed(sigma)));

    // ---- a star on sigma's session is kept on sigma
    ev(`document.getElementById('crumb-star').click(); return true;`);
    await sleep(1500);
    const sigmaStars = path.join(sigma.home, '.config', 'conn-transcript-reader', 'stars.json');
    const macStars = path.join(mac.home, '.config', 'conn-transcript-reader', 'stars.json');
    const onSigma = fs.existsSync(sigmaStars) ? JSON.parse(fs.readFileSync(sigmaStars, 'utf8')).stars.map((s) => s.conv) : [];
    const onMac = fs.existsSync(macStars) ? JSON.parse(fs.readFileSync(macStars, 'utf8')).stars.map((s) => s.conv) : [];
    check(onSigma.includes(SIGMA_ID) && !onMac.includes(SIGMA_ID), 'a star on sigma\'s session is kept on sigma and not in the Mac\'s own stars file', JSON.stringify({ onSigma, onMac }));

    // ---- sigma down: Send is off with the reason, nothing queued
    const stopped = sigma.run('setup/node/node.sh', 'stop');
    check(stopped.status === 0, 'sigma\'s node stopped');
    await until(`const l = document.querySelector('#machines .m-line'); return { ok: Boolean(l && /not reachable since ${hhmm}/.test(l.textContent)) };`, 'sigma to show as not reachable', 45000);
    type('anyone there?');
    await sleep(500);
    const down = dock();
    check(down.disabled === true && /^sigma-1 is not reachable since \d\d:\d\d: Send is off, nothing is queued\.$/.test(down.status), 'with sigma down Send is off and says why, and nothing is queued', JSON.stringify(down));
    shot('06-sigma-down-send-off.png');
    const starDown = ev(`document.getElementById('crumb-star').click(); return true;`);
    await sleep(600);
    const starNote = ev(`return document.getElementById('main').innerText.includes('is not reachable since') || document.body.innerText.includes('a star cannot change now');`);
    check(starDown === true && starNote === true, 'a star cannot change while sigma is down, and the page says so', String(starNote));
    ev(`${planReply}.querySelector('.hide-msg').click(); return true;`);
    await sleep(600);
    const hideDown = ev(`return { said: document.body.innerText.includes('what is hidden cannot change now'), drawn: Boolean(${planReply}) };`);
    check(hideDown.said === true && hideDown.drawn === true && hiddenOn(sigma).length === 0, 'a reply of sigma cannot be hidden while it is down, the page says so, and the reply stays', JSON.stringify(hideDown));
    shot('07-sigma-down-hide-refused.png');
    check(typed(sigma).length === 5, 'nothing was typed while it was down', JSON.stringify(typed(sigma)));
  } catch (error) {
    check(false, 'the check ran to its end', error.message);
  }
  stop();
  const failed = results.filter((r) => !r.ok);
  process.stdout.write(`\n${results.length - failed.length} passed, ${failed.length} failed\n`);
  process.exit(failed.length ? 1 : 0);
})();
