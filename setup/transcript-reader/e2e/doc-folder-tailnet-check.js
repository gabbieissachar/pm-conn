#!/usr/bin/env node
'use strict';

// Files > Folder on the phone, at phone width, over the tailnet path, in a real browser (chrome-devtools-axi, real taps and typing). By hand, not part of `node --test` (it needs
// chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-folder-tailnet-check.js <scratch folder> [screenshots folder]
//
// The reader is the lab (pane_lab.py: made-up session logs under a scratch HOME, a copy of this reader's code with its own out/, a fake Herdr) with the phone's plain listener on a spare
// port (bound to 127.0.0.1, as the node tests bind it, so no Tailscale is needed) behind a scratch passcode: to a browser it is another site than the lab's loopback address, with its
// own cookie and storage, as the phone's Tailscale address is. Nothing real is touched: no owner's session log, Herdr, port, passcode or folder (the folders listed are the lab's home).
//
// the owner, 2026-11-21 (the phone sees everything the Mac sees in Files > Folder), and a phone held to named folders (CONN_READER_PHONE_ROOTS) browses only those, never
// a dot file or dot folder and never the reader's own out/. This check is of the narrowed phone: the lab gives it its scratch home as its one root. It checks, on a 390 px touch screen at the tailnet address:
//   - before the sign-in the page is the passcode page and the folder routes answer 401 sign_in_required; the passcode is typed and the button pressed;
//   - the Documents view's Files page has Groups | Folder; a file of the conversation is opened; Folder shows the folder it is in, with the way up and the folders and files;
//   - Go up, Go up again to the top of the phone's root (no way up there, and no dot folder such as .claude listed), down into a folder, down again; a dot folder and a dot file are refused when asked
//     for by path (403 outside) though they are there;
//   - a file of each kind opened from the folder on the phone: a Markdown file, a page (its frame loads over the tailnet with no cookie of its own), a picture (it is drawn);
//   - what stays left out is a link out of the home folder (every file is listed since 2026-12-03, a .txt too), and the way back from a folder that cannot be read;
//   - no sideways scroll, rows and buttons big enough to tap, light and dark, the folder still there after a reload;
//   - the server's log has no refused request on the phone's listener during the whole walk, and a sign-in line.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_DOCS = process.env.LAB_DOCS || '2';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-folder-tailnet-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-folder-tailnet-check');

const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const clickSel = (selector) => run(`await page.click(${JSON.stringify(selector)});`);
const shot = (name) => axi('screenshot', path.join(shots, name));
const PHONE = '390x844x2,mobile,touch';
const scheme = (name) => axi('emulate', '--viewport', PHONE, '--color-scheme', name);

// What the Files panel shows now: the way switch, the path line, the count line, the rows (kind, words, whether it is the open file) and the document on screen.
const PANEL = [
  `window.__rows = (box) => box ? [...box.querySelectorAll('.frow')].map((r) => (r.classList.contains('up') ? '^' : r.classList.contains('dir') ? '/' : '') + r.querySelector('.nm').textContent + (r.getAttribute('aria-current') === 'true' ? '*' : '')) : [];
   window.__open = () => (document.querySelector('.doc-body h1') || {}).textContent || (document.querySelector('.htmlview') ? 'page' : document.querySelector('.imgview') ? 'picture' : '');
   return true;`,
  `window.__panel = () => { const q = (s) => [...document.querySelectorAll(s)].filter((e) => e.offsetParent !== null); const box = q('.fp-browse')[0], t = box && box.querySelector('.bpath-text');
     const err = box && box.querySelector('.fp-empty');
     return { view: q('.fp-view .btn').map((b) => b.textContent + (b.getAttribute('aria-pressed') === 'true' ? '*' : '')), groups: q('.ghead').length, path: t ? t.textContent : null, title: t ? t.title : null,
       count: box && box.querySelector('.fp-count') ? box.querySelector('.fp-count').textContent : null, rows: window.__rows(box), open: window.__open(), empty: err ? err.textContent : null }; }; return true;`,
];
const installPanel = () => PANEL.forEach((code) => ev(code));
const ready = () => { if (!ev('return typeof window.__panel === "function" && typeof window.__rows === "function";')) installPanel(); };
const panel = () => { ready(); return ev('return window.__panel();'); };
const geo = () => ev(`return { vw: innerWidth, over: document.documentElement.scrollWidth > innerWidth, origin: location.origin };`);
// A tap on the row with these words in the panel's list (a real touch-sized click on it).
const rowSel = (words) => { const i = ev(`const rows = [...document.querySelectorAll('.fp-browse .frow')].filter((e) => e.offsetParent !== null); const at = rows.findIndex((r) => r.querySelector('.nm').textContent === ${JSON.stringify(words)}); if (at < 0) return -1; rows[at].setAttribute('data-hit', '1'); return at;`); return i < 0 ? null : '.fp-browse .frow[data-hit="1"]'; };
const clearHit = () => ev(`document.querySelectorAll('[data-hit]').forEach((e) => e.removeAttribute('data-hit')); return true;`);
const clickRow = (words) => { const sel = rowSel(words); if (!sel) throw new Error('no row ' + words); clickSel(sel); clearHit(); };
const toView = (key) => { ev(`const b = [...document.querySelectorAll('.fp-view .btn')].find((x) => x.dataset.view === ${JSON.stringify(key)} && x.offsetParent !== null); if (!b) return false; b.setAttribute('data-hit', '1'); return true;`); clickSel('.fp-view .btn[data-hit="1"]'); clearHit(); };
// What the phone does to get back from a file to the list: the "‹ Files" button (or the quick one).
const backToFiles = () => ev(`const f = [...document.querySelectorAll('button')].find((b) => /^‹ Files/.test(b.textContent)); const q = document.getElementById('files-quick'); if (q && !q.hidden) q.click(); else if (f) f.click(); return true;`);
const guardRefusals = (log) => fs.readFileSync(log, 'utf8').split('\n').filter((l) => /Guard: refused/.test(l));

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, tailnetPage, passcode, log, stop } = await startLab(folder, { CONN_READER_PHONE_ROOTS: (made) => made.home }, { tailnet: true });
  const docs = path.join(lab.home, 'lab-docs');
  const origin = new URL(tailnetPage).origin;
  try {
    // A tree around the files the conversation names: nothing in it is named by a message.
    fs.mkdirSync(path.join(docs, 'sub-a', 'deeper'), { recursive: true });
    fs.mkdirSync(path.join(docs, '.hidden-dir'), { recursive: true });
    fs.writeFileSync(path.join(docs, 'sub-a', 'inner.md'), '# Inner file\n\nA file in a folder nobody named.\n');
    fs.writeFileSync(path.join(docs, 'sub-a', 'page.html'), '<!doctype html><title>Page</title><h1>A page in sub-a</h1>');
    fs.writeFileSync(path.join(docs, 'sub-a', 'shot.png'), Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64'));
    fs.writeFileSync(path.join(docs, 'sub-a', 'deeper', 'deep.md'), '# Deep file\n');
    fs.writeFileSync(path.join(docs, 'notes.txt'), 'a text file: listed, and opened as plain text');
    fs.writeFileSync(path.join(docs, '.hidden.md'), '# A dot file\n\nOpened from the phone.\n');
    fs.writeFileSync(path.join(docs, '.hidden-dir', 'in-dot.md'), '# In a dot folder\n');
    fs.writeFileSync(path.join(lab.home, 'at-home.md'), '# At home\n');
    fs.mkdirSync(path.join(docs, 'files'));   // code, text, a binary file and a file that may hold secrets: opened from the phone below
    fs.writeFileSync(path.join(docs, 'files', 'run.py'), 'import os\n\n\ndef where() -> str:\n    return os.getcwd()  # on the Mac\n\n\nprint(where())\n');
    fs.writeFileSync(path.join(docs, 'files', 'plain.txt'), 'Plain words.\nSecond line.\n');
    fs.writeFileSync(path.join(docs, 'files', 'blob.bin'), Buffer.from([0, 1, 2, 3, 255, 254]));
    fs.writeFileSync(path.join(docs, 'files', 'credentials.json'), '{"API_TOKEN": "s3cr3t-never-on-the-phone"}\n');
    fs.writeFileSync(path.join(docs, 'files', '.env'), 'API_TOKEN=s3cr3t-never-on-the-phone\n');   // a dot file: not even listed on the phone
    fs.symlinkSync('/etc', path.join(docs, 'out-link'));   // a link that leads out of the home folder: not listed
    fs.mkdirSync(path.join(docs, 'locked'));
    fs.chmodSync(path.join(docs, 'locked'), 0o000);   // a folder that lists as a folder and cannot be read: the way back from a folder that fails

    // ---- 1. before the sign-in: the passcode page, and nothing of the folders
    axi('open', 'about:blank');
    axi('emulate', '--viewport', PHONE, '--color-scheme', 'light');
    axi('open', tailnetPage); await sleep(1200);
    const gate = ev(`return { origin: location.origin, field: Boolean(document.getElementById('p')), button: Boolean(document.getElementById('b')), reader: document.getElementById('main') ? document.getElementById('main').children.length : 0 };`);
    check(gate.origin === origin && gate.field && gate.button && gate.reader === 0, 'on the tailnet address, signed out, the page is the passcode page and not the reader', JSON.stringify(gate));
    ev(`window.__gate = 'asking'; fetch('/api/transcript-reader/dir-list', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ path: ${JSON.stringify(docs)} }) }).then(async (r) => { window.__gate = r.status + ' ' + ((await r.text()).slice(0, 80)); }); return true;`);
    const asked = await until(`return window.__gate !== 'asking' ? { ok: true, gate: window.__gate } : { ok: false };`, 'the answer to a folder list with no sign-in');
    check(/^401 /.test(asked.gate) && /sign_in_required/.test(asked.gate) && !asked.gate.includes('sub-a'), 'and without the sign-in the folder route answers 401 sign_in_required and names nothing', asked.gate);
    shot('01-passcode-390-light.png');

    // ---- 2. sign in as a person does: type the passcode, press the button
    run(`await page.click('#p'); await page.type(${JSON.stringify(passcode)}); await page.click('#b');`);   // the field is focused by a tap, then the keys are typed into it
    await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0 };`, 'the reader after the sign-in', 30000);
    await openPage(tailnetPage, PHONE);   // as the phone's next visit: the session cookie comes back, and the page opens with Follow off
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1200);
    await until(`return { ok: document.querySelectorAll('.ghead').length > 0 };`, 'the groups', 20000);
    installPanel();
    let g = geo();
    check(g.origin === origin && g.vw === 390 && !g.over, 'signed in, the reader is open at the tailnet address on a 390 px screen with no sideways scroll', JSON.stringify(g));
    let p = panel();
    check(p.view.join() === 'Groups*,Folder' && p.groups > 0, 'the Files page has Groups | Folder, with the groups on', JSON.stringify({ view: p.view, groups: p.groups }));
    shot('02-files-groups-390-light.png');

    // ---- 3. open a file of the conversation; Folder shows its folder
    // The groups are folded on a phone: the group that holds the file is opened first, with a tap, then the file.
    const folded = ev(`const h = [...document.querySelectorAll('.ghead')].find((x) => /lab-docs/.test(x.textContent)); if (!h || h.getAttribute('aria-expanded') === 'true') return false; h.setAttribute('data-hit', '1'); return true;`);
    if (folded) { clickSel('.ghead[data-hit="1"]'); clearHit(); await sleep(600); }
    shot('02b-group-open-390-light.png');
    ev(`const row = [...document.querySelectorAll('.frow')].find((n) => n.textContent.includes('notes-1.md')); if (row) row.setAttribute('data-hit', '1'); return Boolean(row);`);
    clickSel('.frow[data-hit="1"]'); clearHit(); await sleep(1500);
    p = panel();
    check(/Notes 1/.test(p.open), 'a tap on a file of the conversation opens it on its own page', p.open);
    shot('03-file-open-390-light.png');
    backToFiles(); await sleep(900);
    toView('folder'); await sleep(1200);
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && p.path === '~/lab-docs/', 'Folder, chosen on the phone, shows the folder the open file is in', JSON.stringify({ view: p.view, path: p.path, empty: p.empty }));
    check(p.title === docs, 'the whole path is the path line\'s tooltip', p.title);
    check(p.rows[0] === '^Go up to ' + path.basename(lab.home), 'the first row is Go up to the folder above (the home folder)', p.rows[0]);
    check(p.rows.slice(1).join() === '/files,/locked,/sub-a,notes-1.md*,notes-2.md,notes.txt,sketch.html', 'then folders first and every file, a .txt too, no dot name (the folder has .hidden-dir and .hidden.md) and no link out', p.rows.slice(1).join());
    check(/3 folders, 4 files/.test(p.count), 'and the count line says what is in it', p.count);
    shot('04-folder-390-light.png');

    // ---- 4. up, to the top of the home folder, and down again
    clickRow('Go up to ' + path.basename(lab.home)); await sleep(1000);
    p = panel();
    check(p.path === '~/' && !p.rows.some((r) => r[0] === '^') && p.rows.includes('/lab-docs') && p.rows.includes('at-home.md') && !p.rows.some((r) => /^\/?\./.test(r)), 'Go up reaches the top of the phone\'s root: no way up from it, and none of its dot folders (.claude) listed', JSON.stringify(p.rows.slice(0, 8)));
    shot('05-home-390-light.png');
    // A dot folder and a dot file are there, and the phone is refused when it asks for one by its path: the server's answer, with the page's own token.
    const askServer = (route, body) => ev(`window.__a = 'asking'; fetch('/api/transcript-reader/${route}', { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-transcript-reader-token': document.querySelector('meta[name=reader-token]').content }, body: JSON.stringify(${JSON.stringify(body)}) }).then(async (r) => { const j = await r.json().catch(() => ({})); window.__a = r.status + ' ' + (j.code || ''); }); return true;`);
    for (const [route, target, what] of [['dir-list', path.join(lab.home, '.claude'), 'the home folder\'s .claude'], ['dir-list', path.join(docs, '.hidden-dir'), 'a dot folder of the open file\'s folder'], ['dir-open', path.join(docs, '.hidden.md'), 'a dot file'], ['dir-open', path.join(docs, 'files', '.env'), 'a .env']]) {
      askServer(route, { path: target });
      const answer = await until(`return window.__a !== 'asking' ? { ok: true, a: window.__a } : { ok: false };`, 'the answer for ' + what);
      check(answer.a === '403 outside', 'asked for by its path, ' + what + ' is refused: 403 outside', answer.a);
    }
    check(fs.existsSync(path.join(docs, '.hidden-dir', 'in-dot.md')) && fs.existsSync(path.join(docs, '.hidden.md')), 'though they are there (the check refuses them, it did not remove them)', '');
    clickRow('lab-docs'); await sleep(800);

    // ---- 5. a folder that cannot be read: it says so, and there is a way back
    clickRow('locked'); await sleep(1000);
    p = panel();
    check(/does not let the reader|gone|not answering/i.test(p.empty || '') && p.rows[0] === '^Back to lab-docs', 'a folder that cannot be read says why on the phone, and offers the way back', JSON.stringify({ empty: p.empty, rows: p.rows }));
    shot('06-unreadable-390-light.png');
    clickRow('Back to lab-docs'); await sleep(900);

    // ---- 6. down into a folder, and a file of each kind
    clickRow('sub-a'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/' && p.rows.join() === '^Go up to lab-docs,/deeper,inner.md,page.html,shot.png', 'a tap on a folder goes down into it, with the files of each kind the reader opens', JSON.stringify({ path: p.path, rows: p.rows }));
    shot('07-sub-a-390-light.png');
    clickRow('deeper'); await sleep(800);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/deeper/' && p.rows.join() === '^Go up to sub-a,deep.md', 'and one level further down', JSON.stringify(p.rows));
    clickRow('Go up to sub-a'); await sleep(800);
    clickRow('inner.md'); await sleep(1500);
    p = panel();
    check(p.open === 'Inner file', 'a Markdown file opens, drawn as the reader draws one', p.open);
    shot('08-markdown-390-light.png');
    backToFiles(); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/' && p.rows.includes('inner.md*'), 'and back to the files the folder is where it was, the open file marked', JSON.stringify({ path: p.path, rows: p.rows }));
    clickRow('page.html'); await sleep(2500);
    p = panel();
    check(p.open === 'page', 'a page opens in its frame', p.open);
    const frameInfo = ev(`const f = document.querySelector('.htmlview iframe, iframe'); return f ? { src: f.src, sandbox: f.getAttribute('sandbox') } : null;`);
    check(frameInfo && frameInfo.src.startsWith(origin + '/api/transcript-reader/html/') && frameInfo.sandbox === 'allow-scripts', 'the frame is the viewer\'s address on the tailnet origin, sandboxed with scripts only', JSON.stringify(frameInfo));
    const tree = axi('snapshot');   // the page's accessibility tree takes in the frame's own document
    check(/A page in sub-a/.test(tree), 'and the frame loaded the page itself over the tailnet, with no cookie of its own (its heading is in the page\'s tree)', (tree.split('\n').find((l) => /A page in sub-a/.test(l)) || 'not found').trim());
    shot('09-page-390-light.png');
    backToFiles(); await sleep(900);
    clickRow('shot.png'); await sleep(2000);
    p = panel();
    const drawn = ev(`const i = document.querySelector('.imgview img'); return i ? { src: i.src, w: i.naturalWidth, h: i.naturalHeight } : null;`);
    check(p.open === 'picture' && drawn && drawn.w > 0 && drawn.src.startsWith(origin + '/api/transcript-reader/html/'), 'a picture opens and is drawn (served by the viewer\'s address on the tailnet origin)', JSON.stringify(drawn));
    shot('10-picture-390-light.png');
    backToFiles(); await sleep(900);
    clickRow('Go up to lab-docs'); await sleep(800);

    // ---- 6b. code, text and notes on the phone: every file is listed, code is shown as code, a binary file and a file that may hold secrets open as notes (the server's, over the tailnet)
    clickRow('files'); await sleep(900);
    p = panel();
    check(p.rows.join() === '^Go up to lab-docs,blob.bin,credentials.json,plain.txt,run.py', 'a folder of code, text, a binary file, a credentials file and a .env lists every file on the phone but the .env', JSON.stringify(p.rows));
    const seen = () => ev(`const d = [...document.querySelectorAll('.filedoc')].find((e) => e.offsetParent !== null); if (!d) return null; const n = d.querySelector('.filenote'); return { lang: d.querySelector('.flang') && d.querySelector('.flang').textContent, spans: d.querySelectorAll('[class*="hljs-"]').length, lines: (d.querySelector('.fgut') || { textContent: '' }).textContent.split('\\n').length, note: n && n.textContent, over: document.documentElement.scrollWidth > innerWidth, secret: document.documentElement.outerHTML.includes('s3cr3t') };`);
    clickRow('run.py'); await sleep(1800);
    let seenNow = seen();
    check(seenNow && seenNow.lang === 'Python' && seenNow.spans > 5 && seenNow.lines === 8 && !seenNow.over, 'a .py file opens on the phone as code: Python, coloured, a number for each of its 8 lines, and no sideways scroll of the page', JSON.stringify(seenNow));
    shot('10b-code-390-light.png');
    backToFiles(); await sleep(900);
    clickRow('plain.txt'); await sleep(1500);
    seenNow = seen();
    check(seenNow && seenNow.lang === 'Plain text' && seenNow.spans === 0 && seenNow.lines === 2, 'a .txt opens as plain text', JSON.stringify(seenNow));
    backToFiles(); await sleep(900);
    clickRow('blob.bin'); await sleep(1500);
    seenNow = seen();
    check(seenNow && /not text/.test(seenNow.note || ''), 'a binary file opens as a note that says it is not text', JSON.stringify(seenNow));
    backToFiles(); await sleep(900);
    clickRow('credentials.json'); await sleep(1500);
    seenNow = seen();
    check(seenNow && /may hold secrets/.test(seenNow.note || '') && !seenNow.secret, 'a credentials file opens as a note ("may hold secrets") and nothing of its contents reached the phone', JSON.stringify(seenNow));
    shot('10c-secret-note-390-light.png');
    backToFiles(); await sleep(900);
    clickRow('Go up to lab-docs'); await sleep(800);

    // ---- 7. a phone is a touch screen: sizes, no sideways scroll
    g = geo();
    const sizes = ev(`const r = [...document.querySelectorAll('.fp-browse .frow')].filter((e) => e.offsetParent !== null).map((e) => Math.round(e.getBoundingClientRect().height)); const v = [...document.querySelectorAll('.fp-view .btn')].filter((e) => e.offsetParent !== null).map((e) => Math.round(e.getBoundingClientRect().height)); const a = document.querySelector('.bpath-again'); return { rows: Math.min(...r), view: Math.min(...v), again: a ? Math.round(a.getBoundingClientRect().height) : 0 };`);
    check(!g.over && sizes.rows >= 44 && sizes.view >= 40 && sizes.again >= 44, 'with no sideways scroll, and rows, the switch and the read-again button big enough to tap', JSON.stringify({ over: g.over, ...sizes }));

    // ---- 8. the groups gain what was opened, and Groups is as it was
    toView('groups'); await sleep(900);
    p = panel();
    const groupText = ev(`return [...document.querySelectorAll('.ghead')].map((x) => x.textContent.replace(/\\s+/g, ' ').trim());`);
    check(p.view.join() === 'Groups*,Folder' && p.groups > 0 && groupText.some((t) => /sub-a/.test(t)), 'back on Groups, the groups are there with one for the folder of the files opened from the list', groupText.join(' | '));
    toView('folder'); await sleep(900);

    // ---- 9. a reload keeps Folder, on the folder of the open file; light and dark
    await openPage(tailnetPage, PHONE);
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1200);
    await until(`return { ok: document.querySelectorAll('.frow').length > 0 || document.querySelectorAll('.ghead').length > 0 };`, 'the files after a reload', 25000);
    installPanel();
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && /^~\/lab-docs\/?/.test(p.path || '') && p.rows.length > 0, 'a reload (the session cookie comes back by itself) keeps Folder on a folder with rows', JSON.stringify({ view: p.view, path: p.path, rows: p.rows.slice(0, 3) }));
    scheme('dark'); await sleep(900);
    shot('11-folder-390-dark.png');
    clickRow('sub-a'); await sleep(900);
    shot('12-sub-a-390-dark.png');
    scheme('light'); await sleep(500);

    // ---- 10. the whole walk went through the phone's listener without a refused request
    const refused = guardRefusals(log);
    check(refused.length === 0, 'the server\'s log has no refused request in the whole walk', refused.slice(0, 3).join(' | '));
    const signins = fs.readFileSync(log, 'utf8').split('\n').filter((l) => /sign-?in/i.test(l));
    check(signins.length > 0 && signins.every((l) => !l.includes(passcode)), 'and a sign-in line, with the passcode nowhere in it', signins.slice(0, 2).join(' | '));
  } finally { try { fs.chmodSync(path.join(docs, 'locked'), 0o755); } catch (e) { /* not made */ } }
  finish(stop);
})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
