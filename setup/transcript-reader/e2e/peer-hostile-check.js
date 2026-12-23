#!/usr/bin/env node
'use strict';

// One reader page for two machines, and hostile text from the other one, in a real headless browser (chrome-devtools-axi). By hand, not part of `node --test` (it needs chrome-devtools-axi):
//
//   node setup/transcript-reader/e2e/peer-hostile-check.js [screenshots folder]
//
// It builds two labs with setup/node/lab.js and starts two nodes with node.sh: "sigma" (a shared machine: the peer lane on its own socket) whose one conversation is hostile text (raw HTML with
// onerror and onload handlers, script tags, javascript: links, a form, a path of its own home), and "mac" (a private machine, links file to sigma, its own conversation). Every server is on a unix
// socket; the browser reaches the Mac node through a loopback bridge on the lab's own port (never 8768, 8767, 8443 or 4387) that the check starts and stops. Nothing real is read: made-up
// transcripts in a lab home, a fake Herdr. It checks, in the page the Mac's browser opens: both machines' sessions in one picker with the machine named, sigma's chip and line,
// no file link to a path of sigma's that sigma did not list; that nothing sigma wrote ran (and what the browser's script policy does with markup that gets into the page by another way: refuses it); and
// what the page shows when the link is cut (sigma greyed, "unknown since", the conversation read from the node's cache, the Mac's own session untouched) and when it comes back.

const fs = require('fs');
const { spawn } = require('child_process');
const path = require('path');
const axiLib = require('./axi');
const { makeLab } = require('../../node/lab');

const shots = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'peer-hostile-shots'));
fs.mkdirSync(shots, { recursive: true });
const { check, axi, ev, until, sleep, results } = axiLib.make('mm-s1-peer-hostile-check');

const MAC_ID = 'dddddddd-4444-4444-8444-444444444444';
const SIGMA_ID = 'eeeeeeee-5555-4555-8555-555555555555';
const HOSTILE = [
  'Here is the result, see /home/user/notes.md for it.',
  '',
  '<img src=x onerror="window.__pwned=\'img\'">',
  '<svg onload="window.__pwned=\'svg\'"></svg>',
  '<script>window.__pwned=\'script\'</script>',
  '[click me](javascript:window.__pwned=\'md-link\')',
  '<a href="javascript:window.__pwned=\'a\'" id="evil-a">evil link</a>',
  '<iframe src="javascript:window.__pwned=\'iframe\'"></iframe>',
  '<form action="/api/transcript-reader/send" method="post" id="evil-form"><button>x</button></form>',
  '`<img src=x onerror="window.__pwned=\'code\'">`',
  '',
  'The end.',
].join('\n');

// A loopback bridge from the lab's own port to the Mac node's socket, in a process of its own: the driver below blocks on chrome-devtools-axi calls, which would starve a bridge in this process.
const BRIDGE = `const net = require('net'); const [port, socket] = process.argv.slice(1);
net.createServer((c) => { const u = net.connect(socket); c.pipe(u); u.pipe(c); const e = () => { c.destroy(); u.destroy(); }; c.on('error', e); u.on('error', e); c.on('close', e); u.on('close', e); })
  .listen(Number(port), '127.0.0.1', () => process.stdout.write('READY\\n'));`;
async function bridge(port, socket) {
  const child = spawn(process.execPath, ['-e', BRIDGE, String(port), socket], { stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((resolve, reject) => { child.stdout.once('data', resolve); child.once('exit', () => reject(new Error('the bridge did not start'))); });
  return { close: () => child.kill() };
}

(async () => {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1', session: { id: SIGMA_ID, user: 'A </script><script>window.__pwned=\'break\'</script> question from sigma', reply: HOSTILE } });
  const mac = await makeLab({ tier: 'private', id: 'mac', label: 'The Mac', session: { id: MAC_ID, user: 'hello from the mac', reply: 'The reply on the mac, with /Users/user/notes.md in it.' } });
  let tcp = null;
  const stop = () => { try { axi('stop'); } catch { /* not running */ } try { mac.stop(); } catch { /* gone */ } try { sigma.stop(); } catch { /* gone */ } if (tcp) tcp.close(); };
  try {
    for (const lab of [sigma, mac]) { const built = lab.build(); if (built.status !== 0) throw new Error('build failed: ' + built.stdout + built.stderr); }
    mac.setLinks([{ id: 'sigma', label: 'sigma-1', tier: 'shared', socket: sigma.peerSocket }]);
    for (const lab of [sigma, mac]) { const started = lab.run('setup/node/node.sh', 'start'); if (started.status !== 0) throw new Error('start failed: ' + started.stdout + started.stderr); }
    tcp = await bridge(mac.readerPort, mac.readerSocket);
    const page = `http://localhost:${mac.readerPort}/setup/transcript-reader/out/live/index.html`;
    const shot = (name) => axi('screenshot', path.join(shots, name));

    axi('open', 'about:blank');
    axi('emulate', '--viewport', '1100x900x1');
    axi('open', page + `#s=${SIGMA_ID}`);
    await until(`return { ok: document.getElementById('main') && document.getElementById('main').innerText.includes('The end.') };`, 'the conversation of sigma to be drawn', 40000);
    await sleep(800);

    // ---- both machines in one list, the machine named
    const options = ev(`const sel = document.querySelector('select[name=session]'); return [...sel.options].map(o => o.text);`);
    check(options.length === 2 && options.some((t) => t.startsWith('sigma-1 · ')) && options.some((t) => !t.startsWith('sigma-1')), 'the picker lists both machines\' sessions, sigma\'s led by its machine', JSON.stringify(options));
    const lines = ev(`return [...document.querySelectorAll('#machines .m-line')].map(e => e.textContent);`);
    check(lines.length === 1 && /^sigma-1 · up · 1 session$/.test(lines[0]), 'one line for the other machine, up', JSON.stringify(lines));
    const chip = ev(`const c = document.querySelector('.mchip'); return c ? c.textContent : null;`);
    check(chip === 'sigma-1', 'a chip names the machine of the conversation on screen', String(chip));
    const text = ev(`return document.getElementById('main').innerText;`);
    check(text.includes('A </script><script>window.__pwned=\'break\'</script> question from sigma') && text.includes('<img src=x onerror='), 'sigma\'s text is drawn as text: the markup shows as written', '');
    shot('01-sigma-conversation-on-the-mac-page.png');

    // ---- nothing sigma wrote ran
    const pwned = ev(`return { value: typeof window.__pwned === 'undefined' ? null : window.__pwned };`);
    check(pwned.value === null, 'nothing sigma wrote ran: window.__pwned is not set', JSON.stringify(pwned));
    const live = ev(`return { handlers: document.querySelectorAll('[onerror],[onload],[onclick]').length, jsLinks: [...document.querySelectorAll('a')].filter(a => /^javascript:/i.test(a.getAttribute('href') || '')).length, forms: document.querySelectorAll('#main form').length, frames: document.querySelectorAll('#main iframe').length };`);
    check(live.handlers === 0 && live.jsLinks === 0 && live.forms === 0 && live.frames === 0, 'sigma\'s markup was not turned into live elements', JSON.stringify(live));
    // what the policy does when markup does get into the page by another way (a drawing bug): the browser refuses it
    ev(`document.getElementById('main').insertAdjacentHTML('beforeend', '<img src="x" onerror="window.__pwned=1"><a id="inj" href="javascript:window.__pwned=2">x</a>'); document.getElementById('inj').click(); return true;`);
    await sleep(600);
    const injected = ev(`return { value: typeof window.__pwned === 'undefined' ? null : window.__pwned };`);
    check(injected.value === null, 'markup that gets into the page by another way still runs nothing: an inline handler and a javascript: link are refused by the script policy', JSON.stringify(injected));
    const consoleText = axi('console');
    check(/Content Security Policy|Content-Security-Policy/i.test(consoleText), 'the browser says so in its console: a Content Security Policy refusal', consoleText.split('\n').filter((l) => /policy/i.test(l)).slice(0, 2).join(' | '));

    // ---- Send waits for words; no file link of sigma's path; the Mac's own conversation is linked as ever
    const dock = ev(`const send = document.getElementById('dock-send') || document.querySelector('#dock button.send, #dock [data-dock=send]'); const status = document.getElementById('dock-status'); return { sendDisabled: send ? send.disabled : null, status: status ? status.textContent : null, dock: document.getElementById('dock') ? document.getElementById('dock').innerText.slice(0, 400) : '' };`);
    check(/^To alpha/.test(dock.status || '') && dock.sendDisabled === true, 'Send is on for sigma\'s session (slice S3: the bar says "To alpha" and waits for words), and sigma\'s text cannot send anything by itself', JSON.stringify(dock).slice(0, 300));
    const refs = ev(`return document.querySelectorAll('#main a.file-ref').length;`);
    check(refs === 0, 'a path of sigma\'s home in its reply is not linked (no host is handed a path of another machine)', String(refs));
    ev(`const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find(o => !o.text.startsWith('sigma-1')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
    await until(`return { ok: document.getElementById('main').innerText.includes('The reply on the mac') };`, 'the Mac\'s own conversation', 20000);
    const ownRefs = ev(`return document.querySelectorAll('#main a.file-ref').length;`);
    check(ownRefs === 1, 'the Mac\'s own conversation links its path as ever', String(ownRefs));
    const ownDock = ev(`const d = document.getElementById('dock'); return d ? d.innerText.slice(0, 300) : '';`);
    check(!/Send to another machine is not built yet/.test(ownDock), 'and offers Send as ever', ownDock.replace(/\n/g, ' | ').slice(0, 160));
    shot('02-the-macs-own-conversation.png');

    // ---- cut the link: sigma greyed, the Mac untouched
    ev(`const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find(o => o.text.startsWith('sigma-1')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
    await sleep(800);
    const stopped = sigma.run('setup/node/node.sh', 'stop');
    check(stopped.status === 0, 'sigma\'s node stopped (the link is cut)');
    const grey = await until(`const l = document.querySelector('#machines .m-line'); return { ok: Boolean(l && /not reachable since \\d\\d:\\d\\d/.test(l.textContent)), line: l && l.textContent };`, 'the page to show sigma as not reachable', 45000);
    check(/^sigma-1 · not reachable since \d\d:\d\d · showing its list, last changed at \d\d:\d\d$/.test(grey.line), 'the machine line says not reachable since a time, and that the last list is shown with when it last changed', grey.line);
    const downChip = ev(`const c = document.querySelector('.mchip'); return c ? { text: c.textContent, down: c.classList.contains('down') } : null;`);
    check(downChip && downChip.down, 'the chip of the conversation on screen is greyed', JSON.stringify(downChip));
    const opts = ev(`const sel = document.querySelector('select[name=session]'); return [...sel.options].map(o => o.text);`);
    check(opts.some((t) => /^sigma-1 · unknown since \d\d:\d\d · alpha/.test(t) && !/closed pane/.test(t)), 'sigma\'s session in the picker reads "unknown since" in place of its state, and is not called a closed pane', JSON.stringify(opts));
    const origin = ev(`const o = document.querySelector('#controls .summary'); return o ? o.textContent : null;`);
    check(/Last seen in Herdr work/.test(origin || ''), 'the line under the picker says where it was last seen, not that its pane closed', String(origin));
    const shown = ev(`return document.getElementById('main').innerText.includes('The end.');`);
    check(shown === true, 'the conversation opened before is still on screen', '');
    const cachedNote = ev(`const n = [...document.querySelectorAll('.kept-note')].map(e => e.textContent).find(t => /Showing this conversation as of/.test(t)); return n || null;`);
    // the note appears when the page loads the object again (a reload); the object is read from what the node kept
    axi('open', 'about:blank');
    axi('open', page + `#s=${SIGMA_ID}`);
    await until(`return { ok: document.getElementById('main') && document.getElementById('main').innerText.includes('The end.') };`, 'the kept conversation after a reload', 40000);
    const note = ev(`const n = [...document.querySelectorAll('.kept-note')].map(e => e.textContent).find(t => /Showing this conversation as of/.test(t)); return n || null;`);
    check(/^Showing this conversation as of \d\d:\d\d: sigma-1 is not reachable\.$/.test(note || ''), 'read from the node\'s cache, the page says "as of" a time', String(note || cachedNote));
    shot('03-sigma-not-reachable.png');
    ev(`const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find(o => !o.text.startsWith('sigma-1')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
    await until(`return { ok: document.getElementById('main').innerText.includes('The reply on the mac') };`, 'the Mac\'s own conversation with sigma down', 20000);
    const stateOk = ev(`return document.getElementById('live') ? document.getElementById('live').textContent : null;`);
    check(stateOk === 'live', 'the Mac\'s own page is still live while sigma is not reachable', String(stateOk));

    // ---- the link comes back
    const started = sigma.run('setup/node/node.sh', 'start');
    check(started.status === 0, 'sigma\'s node started again');
    const back = await until(`const l = document.querySelector('#machines .m-line'); return { ok: Boolean(l && /^sigma-1 · up/.test(l.textContent)), line: l && l.textContent };`, 'the page to show sigma as up again', 60000);
    check(true, 'the page lists sigma again with no reload', back.line);
    shot('04-sigma-back.png');
  } catch (error) {
    check(false, 'the check ran to its end', error.message);
  }
  stop();
  const failed = results.filter((r) => !r.ok);
  process.stdout.write(`\n${results.length - failed.length} passed, ${failed.length} failed\n`);
  process.exit(failed.length ? 1 : 0);
})();
