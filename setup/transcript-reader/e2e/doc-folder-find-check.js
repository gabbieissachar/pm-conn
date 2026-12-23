#!/usr/bin/env node
'use strict';

// The pinned folders and the search box of Files > Folder, in a real browser (chrome-devtools-axi, real clicks, taps and typing), at the computer's width and on a phone, against a lab copy of the
// reader on its own port with a fake Herdr and the phone's plain listener on a second spare port behind a scratch passcode (never a real pane, never the owner's server or passcode; the folders
// listed are the lab's own home). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-folder-find-check.js <scratch folder> [screenshots folder]
//
// the owner, 2026-12-04. It checks, at the computer (1000 px, light and dark, and the
// expanded dialog's panel):
//   - Folder has a pin button on the path line and a search box, and no pinned section while nothing is pinned;
//   - the pin button pins the folder on screen (pressed, "Unpin this folder"), the pinned folders are a group with a row each in the order they were pinned, the folder on screen marked,
//     and one tap on a pinned row opens it, from any folder; an x unpins one, and so does the pin button; the list is the server's (a reload, and a pin made behind the page's back,
//     which the next poll brings in);
//   - a pinned folder that is gone says so in place of its path, is not opened by a tap, and can be removed;
//   - typing in the search box finds folders and files by name under the folder on screen (the best first, each with where it is), the words marked, the count, the pins whose name has the
//     words on top, a click on a folder goes into it and clears the search, a click on a file opens it with its folder on screen, Enter opens the first, Esc and the x empty the box, a
//     search with no match offers the same words from the folder above, a dependency folder is not searched, and a secret file is found by its name and opens as a note;
//   - the page does not ask the server in a loop while idle;
//   - contrast (WCAG AA) of what is new, light and dark.
// and on a 390 px touch screen at the phone's address, signed in with the passcode: the pins made at the computer are there (one list), a tap opens one, a pin made there is at the computer,
// a search finds the same, rows and buttons are big enough to tap, no sideways scroll, and the server logged no refused request on the phone's listener.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_DOCS = process.env.LAB_DOCS || '2';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-folder-find-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-folder-find-check');

const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const clickSel = (selector) => run(`await page.click(${JSON.stringify(selector)});`);
const shot = (name) => axi('screenshot', path.join(shots, name));
let VP = '1000x900x1';
const PHONE = '390x844x2,mobile,touch';
const scheme = (name) => axi('emulate', '--viewport', VP, '--color-scheme', name);
const viewport = (vp, name = 'light') => { VP = vp; scheme(name); };

// What the Folder way shows now, in pieces small enough for chrome-devtools-axi's argument limit.
const PANEL = [
  `window.__q = (s) => [...document.querySelectorAll(s)].filter((e) => e.offsetParent !== null);
   window.__txt = (e) => (e ? e.textContent.replace(/\\s+/g, ' ').trim() : null);
   window.__rows = (box) => box ? [...box.querySelectorAll('.frow')].map((r) => (r.classList.contains('up') ? '^' : r.classList.contains('dir') ? '/' : '') + r.querySelector('.nm').textContent + (r.getAttribute('aria-current') === 'true' ? '*' : '')) : [];
   window.__open = () => (document.querySelector('.doc-body h1') || {}).textContent || (document.querySelector('.filedoc .filenote') ? 'note' : document.querySelector('.filedoc .filebox') ? 'code' : '');
   return true;`,
  `window.__found = () => window.__q('.fp-browse .bbody .frow').map((r) => (r.classList.contains('up') ? '^' : r.classList.contains('dir') ? '/' : '') + r.querySelector('.nm').textContent + (r.querySelector('.gpath') ? '@' + r.querySelector('.gpath').textContent : '') + (r.querySelector('.ic').dataset.kind ? '#' + r.querySelector('.ic').dataset.kind : ''));
   window.__pins = () => window.__q('.fp-browse .prow').map((r) => { const b = r.querySelector('.frow'); return { name: r.querySelector('.nm').textContent, line: r.querySelector('.gpath').textContent, gone: b.getAttribute('aria-disabled') === 'true', current: b.getAttribute('aria-current') === 'true', note: r.querySelector('.gpath').classList.contains('note') }; });
   return true;`,
  `window.__f0 = () => { const box = window.__q('.fp-browse')[0]; if (!box) return null;
     const t = box.querySelector('.bpath-text'), pin = box.querySelector('.bpath-pin'), si = box.querySelector('.bsearch input');
     return { path: t ? t.textContent : null, pin: pin ? { pressed: pin.getAttribute('aria-pressed'), label: pin.getAttribute('aria-label'), disabled: pin.disabled } : null,
       search: si && si.offsetParent ? { value: si.value, placeholder: si.placeholder } : null }; }; return true;`,
  `window.__f = () => { const box = window.__q('.fp-browse')[0]; if (!box) return null;
     const pg = box.querySelector('.fpins'), head = pg && pg.querySelector('.ghead'), body = pg && pg.querySelector('.gbody');
     return { ...window.__f0(), pinHead: window.__txt(head), pinOpen: body ? !body.hidden : null, pins: window.__pins(),
       count: window.__txt(box.querySelector('.bbody .fp-count')), note: window.__txt(box.querySelector('.fp-note:not(.bad)')), empty: window.__txt(box.querySelector('.bbody .fp-empty')), rows: window.__found(), open: window.__open() }; }; return true;`,
];
const installPanel = () => PANEL.forEach((code) => ev(code));
const ready = () => { if (!ev('return typeof window.__f === "function" && typeof window.__found === "function";')) installPanel(); };
const panel = () => { ready(); return ev('return window.__f();'); };
const geo = () => ev(`return { vw: innerWidth, over: document.documentElement.scrollWidth > innerWidth, origin: location.origin };`);
const reqCount = (re) => ev(`return performance.getEntriesByType('resource').filter((r) => ${re}.test(r.name)).length;`);
// A real click on the element a snippet of page code finds (it is marked, clicked by the browser, and unmarked).
const clickBy = (js, what) => {
  const ok = ev(`const el = (() => { ${js} })(); if (!el || el.offsetParent === null) return false; el.setAttribute('data-hit', '1'); return true;`);
  if (!ok) throw new Error('nothing to click: ' + what);
  clickSel('[data-hit="1"]');
  ev(`document.querySelectorAll('[data-hit]').forEach((e) => e.removeAttribute('data-hit')); return true;`);
};
const rowNamed = (words, box = '.fp-browse .frow') => `return window.__q(${JSON.stringify(box)}).find((r) => r.querySelector('.nm').textContent === ${JSON.stringify(words)});`;
const clickRow = (words) => clickBy(rowNamed(words), 'row ' + words);
const clickResult = (words) => clickBy(rowNamed(words, '.fp-browse .bbody .frow'), 'result ' + words);
const clickPin = (words) => clickBy(`return window.__q('.fp-browse .prow .frow').find((r) => r.querySelector('.nm').textContent === ${JSON.stringify(words)});`, 'pin ' + words);
const unpinRow = (words) => clickBy(`const r = window.__q('.fp-browse .prow').find((p) => p.querySelector('.nm').textContent === ${JSON.stringify(words)}); return r && r.querySelector('.prow-x');`, 'x of ' + words);
const clickPinButton = () => clickBy(`return window.__q('.fp-browse .bpath-pin')[0];`, 'the pin button');
const clickAgain = () => clickBy(`return window.__q('.fp-browse .bpath-again')[0];`, 'read again');
const toView = (key) => clickBy(`return [...document.querySelectorAll('.fp-view .btn')].find((x) => x.dataset.view === ${JSON.stringify(key)} && x.offsetParent !== null);`, 'view ' + key);
// The box is focused as a person does it (a tap into it; chrome-devtools-axi's page.click sends a click and no focus, so the box is focused by the page), then the keys are typed into it.
const focusBox = () => ev(`const i = document.querySelector('.fp-browse .bsearch input'); i.focus(); return document.activeElement === i;`);
const typeIn = (text) => { if (!focusBox()) throw new Error('the search box did not take the focus'); run(`await page.type(${JSON.stringify(text)});`); };
const press = (key) => axi('press', key);
const clearBox = () => { focusBox(); ev(`document.querySelector('.fp-browse .bsearch input').select(); return true;`); press('Backspace'); };
const LUM = [
  `const lum = c => { const [r, g, b] = c.match(/[\\d.]+/g).slice(0, 3).map(Number).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
   window.__ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); }; return true;`,
  `window.__contrast = (list) => { const out = {}; for (const [k, s] of list) {
     const e = document.querySelector(s); if (!e) continue; const c = getComputedStyle(e); let bg = c.backgroundColor, n = e;
     while (/rgba\\(.*, 0\\)|transparent/.test(bg) && n.parentElement) { n = n.parentElement; bg = getComputedStyle(n).backgroundColor; }
     out[k] = Math.round(window.__ratio(c.color, bg) * 10) / 10; } return out; }; return true;`,
];
const installLum = () => LUM.forEach((code) => ev(code));
const CONTRAST = JSON.stringify([['pin title', '.fpins .gtitle'], ['pin name', '.frow.fpin .nm'], ['pin path', '.frow.fpin .gpath'], ['count', '.bbody .fp-count'], ['search', '.bsearch input'], ['pin button', '.bpath-pin'], ['gone note', '.frow.fpin.fgone .gpath'], ['result name', '.bbody .frow .nm'], ['result where', '.bbody .frow .gpath']]);
const contrast = () => ev(`return window.__contrast(${CONTRAST});`);
const guardRefusals = (log) => fs.readFileSync(log, 'utf8').split('\n').filter((l) => /Guard: refused/.test(l));
const api = (method, route, body) => ev(`const t = document.querySelector('meta[name="reader-token"]').content; window.__call = 'asking'; fetch('/api/transcript-reader/${route}', { method: '${method}', headers: { 'Content-Type': 'application/json', 'x-transcript-reader-token': t }, body: ${body ? JSON.stringify(JSON.stringify(body)) : 'undefined'} }).then(async (r) => { window.__call = r.status + ' ' + (await r.text()).slice(0, 200); }); return true;`);

let stopLab = null;
(async () => {
  fs.mkdirSync(shots, { recursive: true });
  // This checks a narrowed phone (CONN_READER_PHONE_ROOTS): the lab gives it its scratch home as the one root.
  const { lab, page, tailnetPage, passcode, log, outDir, stop } = await startLab(folder, { CONN_READER_PHONE_ROOTS: (made) => made.home }, { tailnet: true });
  stopLab = stop;
  const docs = path.join(lab.home, 'lab-docs');
  const projects = path.join(lab.home, 'lab-projects');
  const pinsFile = path.join(outDir, 'folder-pins.json');
  const readPins = () => { try { return JSON.parse(fs.readFileSync(pinsFile, 'utf8')).pins.map((p) => path.relative(lab.home, p.path)); } catch (e) { return null; } };
  try {
    const put = (file, text = 'x\n') => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
    // Nothing in this tree is named by a message: a folder named for the search to find (engine-room, engines), a folder that is searched and one that is not (node_modules), a secret file.
    put(path.join(docs, 'sub-a', 'inner.md'), '# Inner file\n\nA file in a folder nobody named.\n');
    put(path.join(docs, 'sub-a', 'deeper', 'engines', 'x.md'), '# Deep engines\n');
    put(path.join(docs, 'engine-room', 'readme.md'), '# Engine room\n');
    put(path.join(docs, 'files', 'run.py'), 'print("hi")\n');
    put(path.join(docs, 'files', '.env'), 'API_TOKEN=s3cr3t-never-on-a-page\n');
    put(path.join(docs, 'node_modules', 'engine-dep', 'index.js'), 'module.exports = 1;\n');
    put(path.join(docs, 'notes.txt'), 'a text file');
    put(path.join(projects, 'alpha-research', 'docs', 'engines', 'a.md'), '# Alpha engines\n');
    put(path.join(projects, 'beta', 'b.md'), '# Beta\n');
    put(path.join(projects, 'doomed', 'd.md'), '# Doomed\n');
    put(path.join(lab.home, 'at-home.md'), '# At home\n');
    const alphaDocs = path.join(projects, 'alpha-research', 'docs', 'engines');

    await openPage(page, '1000x900x1');
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(900);
    await until(`return { ok: document.querySelectorAll('.ghead').length > 0 };`, 'the groups', 20000);
    installPanel(); installLum();
    scheme('light'); await sleep(500);

    // ---- 1. Folder: a pin button and a search box, no pinned section yet
    toView('folder'); await sleep(1200);
    let p = panel();
    check(p.path === '~/lab-docs/' && p.pin && p.pin.pressed === 'false' && p.pin.label === 'Pin this folder', 'Folder has a pin button on the path line, not pressed', JSON.stringify({ path: p.path, pin: p.pin }));
    check(p.search && p.search.value === '' && p.search.placeholder === 'Search inside lab-docs', 'and a search box that says what it searches', JSON.stringify(p.search));
    check(p.pinHead === null && p.pins.length === 0, 'and no pinned section while nothing is pinned', JSON.stringify({ head: p.pinHead, pins: p.pins }));
    check(p.rows[0] === '^Go up to ' + path.basename(lab.home) && p.rows.includes('/sub-a'), 'the folder\'s own rows are as they were', p.rows.slice(0, 4).join());
    shot('01-folder-no-pins-1000-light.png');

    // ---- 2. pin the folder on screen
    clickPinButton(); await sleep(900);
    p = panel();
    check(p.pin.pressed === 'true' && p.pin.label === 'Unpin this folder', 'the pin button pins the folder on screen (pressed, and it now says Unpin)', JSON.stringify(p.pin));
    check(p.pinHead === 'Pinned folders1' && p.pinOpen === true && p.pins.length === 1, 'a Pinned folders group appears, open, with one pin', JSON.stringify({ head: p.pinHead, open: p.pinOpen, pins: p.pins }));
    check(p.pins[0].name === 'lab-docs' && p.pins[0].line === '~/lab-docs' && p.pins[0].current, 'the pin is the folder, with its path under it, and it is marked as the one on screen', JSON.stringify(p.pins[0]));
    check(JSON.stringify(readPins()) === JSON.stringify(['lab-docs']), 'the pin is in the server\'s file, not in the browser', JSON.stringify(readPins()));
    check((fs.statSync(pinsFile).mode & 0o777) === 0o600, 'an owner-only file', (fs.statSync(pinsFile).mode & 0o777).toString(8));
    shot('02-pinned-1000-light.png');

    // ---- 3. pin a second folder from another folder; the order they were pinned in
    clickRow('sub-a'); await sleep(800);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/' && p.pin.pressed === 'false' && p.pins.length === 1 && !p.pins[0].current, 'in another folder the button is not pressed, and the pin of the first is not marked', JSON.stringify({ path: p.path, pin: p.pin, pins: p.pins }));
    clickPinButton(); await sleep(900);
    p = panel();
    check(p.pins.map((x) => x.name).join() === 'lab-docs,sub-a' && p.pins[1].current && p.pinHead === 'Pinned folders2', 'a second pin goes last, and is the one marked', JSON.stringify(p.pins));
    check(JSON.stringify(readPins()) === JSON.stringify(['lab-docs', 'lab-docs/sub-a']), 'in the order they were pinned, on the server', JSON.stringify(readPins()));

    // ---- 4. one tap on a pinned folder, from anywhere
    clickRow('Go up to lab-docs'); await sleep(600); clickRow('Go up to ' + path.basename(lab.home)); await sleep(800);
    p = panel();
    check(p.path === '~/' && p.pin.pressed === 'false' && p.pins.length === 2, 'at the top of the home folder, the pins are still there', JSON.stringify({ path: p.path, pins: p.pins.length }));
    const asksBefore = reqCount('/dir-list/');
    clickPin('sub-a'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/' && p.pins[1].current, 'one tap on a pinned folder opens it', JSON.stringify({ path: p.path, pins: p.pins.map((x) => x.current) }));
    check(reqCount('/dir-list/') - asksBefore === 1, 'with one read of the folder', String(reqCount('/dir-list/') - asksBefore));

    // ---- 5. unpin: with the x, and with the pin button
    unpinRow('lab-docs'); await sleep(900);
    p = panel();
    check(p.pins.map((x) => x.name).join() === 'sub-a' && p.pinHead === 'Pinned folders1', 'the x unpins that folder', JSON.stringify(p.pins));
    check(JSON.stringify(readPins()) === JSON.stringify(['lab-docs/sub-a']), 'on the server too', JSON.stringify(readPins()));
    clickPinButton(); await sleep(900);
    p = panel();
    check(p.pin.pressed === 'false' && p.pinHead === null && p.pins.length === 0 && JSON.stringify(readPins()) === '[]', 'the pin button, pressed again, unpins the folder on screen, and the group goes when none is left', JSON.stringify({ pin: p.pin, head: p.pinHead, file: readPins() }));

    // ---- 6. a pin outside the open file's folder, a reload, and a change made behind the page's back
    clickRow('Go up to lab-docs'); await sleep(600); clickRow('Go up to ' + path.basename(lab.home)); await sleep(700);
    clickRow('lab-projects'); await sleep(700);
    clickRow('alpha-research'); await sleep(700);
    clickRow('docs'); await sleep(700);
    clickRow('engines'); await sleep(700);
    p = panel();
    check(p.path === '~/lab-projects/alpha-research/docs/engines/', 'down to a folder far from the open file', p.path);
    clickPinButton(); await sleep(900);
    clickRow('Go up to docs'); await sleep(600); clickRow('Go up to alpha-research'); await sleep(600); clickRow('Go up to lab-projects'); await sleep(600);
    clickRow('doomed'); await sleep(700);
    clickPinButton(); await sleep(900);
    p = panel();
    check(p.pins.map((x) => x.name).join() === 'engines,doomed' && p.pins[0].line === '~/lab-projects/alpha-research/docs/engines', 'two pins, each shown by its name with its whole path under it (two folders can share a name)', JSON.stringify(p.pins));
    await openPage(page, '1000x900x1');
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1200);
    await until(`return { ok: document.querySelectorAll('.fp-browse .frow').length > 0 };`, 'the folder after a reload', 25000);
    installPanel(); installLum();
    p = panel();
    check(p.pins.map((x) => x.name).join() === 'engines,doomed', 'a reload brings the pins back: they are the server\'s', JSON.stringify(p.pins));
    api('POST', 'folder-pins', { op: 'add', path: path.join(projects, 'beta') });
    await until(`return { ok: window.__call !== 'asking' && /^200 /.test(window.__call) };`, 'the change made behind the page');
    const seen = await until(`return { ok: window.__pins().length === 3, pins: window.__pins().map((x) => x.name) };`, 'the next poll to bring the pin in', 15000);
    check(seen.pins.join() === 'engines,doomed,beta', 'a pin made behind the page\'s back (the phone, another window) arrives at the next poll, with no reload', seen.pins.join());
    unpinRow('beta'); await sleep(900);

    // ---- 7. a pinned folder that is gone
    fs.unlinkSync(path.join(projects, 'doomed', 'd.md'));
    fs.rmdirSync(path.join(projects, 'doomed'));
    clickAgain(); await sleep(1200);
    p = panel();
    const gone = p.pins.find((x) => x.name === 'doomed');
    check(gone && gone.gone && gone.note && gone.line === 'Not there any more', 'a pinned folder that is gone says so in place of its path', JSON.stringify(gone));
    check(p.pins.find((x) => x.name === 'engines').gone === false, 'and one that is there does not', JSON.stringify(p.pins));
    shot('03-gone-pin-1000-light.png');
    const here = p.path;
    clickPin('doomed'); await sleep(700);
    p = panel();
    check(p.path === here, 'a tap on it opens nothing', JSON.stringify({ before: here, after: p.path }));
    unpinRow('doomed'); await sleep(900);
    p = panel();
    check(p.pins.map((x) => x.name).join() === 'engines' && JSON.stringify(readPins()) === JSON.stringify(['lab-projects/alpha-research/docs/engines']), 'it can be removed', JSON.stringify({ pins: p.pins.map((x) => x.name), file: readPins() }));
    clickPin('engines'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-projects/alpha-research/docs/engines/' && p.pin.pressed === 'true', 'and a pin that is there opens, with the pin button pressed', JSON.stringify({ path: p.path, pin: p.pin }));
    // Back to lab-docs for the searches: the folder of the open file.
    clickRow('Go up to docs'); await sleep(600); clickRow('Go up to alpha-research'); await sleep(600); clickRow('Go up to lab-projects'); await sleep(600); clickRow('Go up to ' + path.basename(lab.home)); await sleep(600);
    clickRow('lab-docs'); await sleep(900);

    // ---- 8. the search box: folders and files by name under the folder on screen
    typeIn('engine');
    p = await until(`const f = window.__f(); return { ok: f && f.count && /matches?/.test(f.count), f };`, 'the matches', 15000).then((r) => r.f);
    check(p.rows.join() === '/engine-room@in this folder,/engines@sub-a/deeper', 'typing finds folders by name under the folder on screen, the best first, each with where it is', p.rows.join());
    check(p.count === '2 matches', 'with the count', p.count);
    check(p.pinHead === 'Pinned folders that match1' && p.pins.map((x) => x.name).join() === 'engines', 'and the pinned folder whose name has the words on top (the folder it is in is not searched: it is pinned elsewhere)', JSON.stringify({ head: p.pinHead, pins: p.pins.map((x) => x.name) }));
    const found = ev(`const m = window.__q('.fp-browse .bbody .nm mark').map((x) => x.textContent); return { marks: m, pinMarks: window.__q('.fp-browse .prow .nm mark').map((x) => x.textContent), node: Boolean(window.__q('.fp-browse .bbody .frow').find((r) => /node_modules|engine-dep/.test(r.textContent))) };`);
    check(found.marks.join() === 'engine,engine' && found.pinMarks.join() === 'engine' && !found.node, 'the words are marked in each name, and a dependency folder (node_modules/engine-dep) is not searched', JSON.stringify(found));
    check(p.rows.length === 2 && p.path === '~/lab-docs/', 'the folder\'s own rows give way to the matches, and the path line stays', JSON.stringify({ path: p.path, rows: p.rows.length }));
    shot('04-search-1000-light.png');
    // a click on a folder goes into it, and the search is empty
    clickResult('engines'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/deeper/engines/' && p.search.value === '' && p.count && /1 file/.test(p.count), 'a click on a folder goes into it, and the box is empty', JSON.stringify({ path: p.path, search: p.search, count: p.count }));
    // a file: opens with its folder on screen
    clickRow('Go up to deeper'); await sleep(500); clickRow('Go up to sub-a'); await sleep(500); clickRow('Go up to lab-docs'); await sleep(700);
    typeIn('inner');
    p = await until(`const f = window.__f(); return { ok: f && f.count && /match/.test(f.count), f };`, 'the file match', 15000).then((r) => r.f);
    check(p.rows.join() === 'inner.md@sub-a#md', 'a file is found by its name too, with the folder it is in', p.rows.join());
    clickResult('inner.md'); await sleep(1500);
    p = panel();
    check(p.open === 'Inner file' && p.path === '~/lab-docs/sub-a/' && p.rows.length > 0 && p.search.value === '', 'a click on a file opens it, with its own folder on screen and the box empty', JSON.stringify({ open: p.open, path: p.path, search: p.search }));
    check(ev(`return window.__q('.fp-browse .bbody .frow[aria-current="true"] .nm').map((x) => x.textContent).join();`) === 'inner.md', 'and the file is marked in its folder', '');
    // Enter opens the first match; Esc empties the box
    clickRow('Go up to lab-docs'); await sleep(700);
    typeIn('engine-room');
    await until(`const f = window.__f(); return { ok: f && f.count && /match/.test(f.count) };`, 'the match', 15000);
    press('Enter'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/engine-room/' && p.search.value === '', 'Enter opens the first match', JSON.stringify({ path: p.path, search: p.search }));
    clickRow('Go up to lab-docs'); await sleep(700);
    // A pinned folder that matches is opened by a tap, from the search, and the search is empty after it.
    typeIn('engine');
    await until(`const f = window.__f(); return { ok: f && f.count && /matches/.test(f.count) };`, 'the matches', 15000);
    clickPin('engines'); await sleep(1000);
    p = panel();
    check(p.path === '~/lab-projects/alpha-research/docs/engines/' && p.search.value === '' && p.pinHead === 'Pinned folders1', 'a tap on a pinned folder that matches opens it, and the box is empty', JSON.stringify({ path: p.path, search: p.search, head: p.pinHead }));
    clickRow('Go up to docs'); await sleep(600); clickRow('Go up to alpha-research'); await sleep(600); clickRow('Go up to lab-projects'); await sleep(600); clickRow('Go up to ' + path.basename(lab.home)); await sleep(600);
    clickRow('lab-docs'); await sleep(900);
    typeIn('node');
    await until(`const f = window.__f(); return { ok: f && f.count };`, 'the result', 15000);
    p = panel();
    check(p.rows.join() === '/node_modules@in this folder', 'a dependency folder is found by its own name, though not searched', p.rows.join());
    press('Escape'); await sleep(600);
    p = panel();
    check(p.search.value === '' && p.count && /folders?/.test(p.count) && p.rows.some((r) => r.startsWith('/sub-a')), 'Esc empties the box and the folder\'s rows come back', JSON.stringify({ search: p.search, count: p.count }));
    typeIn('zzqq'); await sleep(900);
    p = panel();
    check(p.count === null && /^Nothing is named \u201czzqq\u201d under lab-docs\.$/.test(p.empty || ''), 'a search with no match says so, once', JSON.stringify({ count: p.count, empty: p.empty }));
    clickBy(`return document.querySelector('.fp-browse .bsearch button');`, 'the x of the box'); await sleep(500);
    p = panel();
    check(p.search.value === '' && p.rows.some((r) => r.startsWith('/sub-a')), 'the x empties the box', JSON.stringify({ search: p.search }));

    // ---- 9. nothing below: the same words from the folder above
    clickRow('sub-a'); await sleep(700);
    typeIn('notes');
    await until(`const f = window.__f(); return { ok: f && f.count };`, 'the result', 15000);
    p = panel();
    check(p.count === null && /Nothing is named/.test(p.empty || '') && p.rows.join() === '^Search from lab-docs', 'with no match below the folder, the way up that keeps the words is offered', JSON.stringify({ count: p.count, rows: p.rows }));
    shot('05-search-empty-1000-light.png');
    clickRow('Search from lab-docs');
    p = await until(`const f = window.__f(); return { ok: f && f.count && /matches/.test(f.count) && f.path === '~/lab-docs/', f };`, 'the matches from the folder above', 15000).then((r) => r.f);
    check(p.path === '~/lab-docs/' && p.search.value === 'notes' && p.rows.some((r) => r.startsWith('notes.txt@in this folder')), 'it searches the folder above for the same words, which stay in the box', JSON.stringify({ path: p.path, search: p.search, rows: p.rows }));
    clearBox(); await sleep(500);

    // ---- 10. a secret file: found by its name, shown as a note
    typeIn('.env');
    p = await until(`const f = window.__f(); return { ok: f && f.count && /match/.test(f.count), f };`, 'the secret match', 15000).then((r) => r.f);
    check(p.rows.join() === '.env@files#secret', 'a file that may hold secrets is found by its name, with its own icon', p.rows.join());
    clickRow('.env'); await sleep(1500);
    p = panel();
    const noteText = ev(`return document.body.innerText;`);
    check(p.open === 'note' && !noteText.includes('s3cr3t'), 'and opens as a note: nothing it holds is on the page', JSON.stringify({ open: p.open }));
    check(p.path === '~/lab-docs/files/', 'with its folder on screen', p.path);
    clickRow('Go up to lab-docs'); await sleep(600);

    // ---- 11. what is typed and then changed is answered for the words that are in the box
    typeIn('engine'); press('Backspace'); press('Backspace');
    await sleep(1200);
    p = panel();
    check(p.search.value === 'engi' && p.rows.length === 2 && p.rows.every((r) => /engi/i.test(r.split('@')[0])) && p.count === '2 matches', 'letters deleted while an answer may be on its way: what shows is for the words that are in the box', JSON.stringify({ search: p.search, rows: p.rows, count: p.count }));
    clearBox(); await sleep(400);

    // ---- 12. idle: no asking in a loop
    const idleFind = reqCount('/dir-find/'), idlePins = reqCount('/folder-pins/'), idleList = reqCount('/dir-list/');
    await sleep(8000);
    check(reqCount('/dir-find/') === idleFind && reqCount('/folder-pins/') === idlePins && reqCount('/dir-list/') === idleList, 'idle, the page does not ask the server for searches, pins or folders again and again (the poll only reads the pins when their count changed)', JSON.stringify({ find: reqCount('/dir-find/') - idleFind, pins: reqCount('/folder-pins/') - idlePins, list: reqCount('/dir-list/') - idleList }));

    // ---- 13. light and dark
    typeIn('engine');
    await until(`const f = window.__f(); return { ok: f && f.count && /match/.test(f.count) };`, 'the matches', 15000);
    let c = contrast();
    check(Object.keys(c).length >= 6 && Object.values(c).every((r) => r >= 4.5), 'light: the pins, the matches, the count, the box and the pin button read against their backgrounds (WCAG AA)', JSON.stringify(c));
    viewport('1000x900x1', 'dark'); await sleep(700);
    c = contrast();
    check(Object.values(c).every((r) => r >= 4.5), 'dark: the same', JSON.stringify(c));
    shot('06-search-1000-dark.png');
    clearBox(); await sleep(500);
    shot('07-pinned-1000-dark.png');
    viewport('1000x900x1', 'light'); await sleep(500);

    // ---- 14. the expanded dialog's panel has them too
    ev(`const e = [...document.querySelectorAll('#controls .btn')].find((x) => x.textContent === 'Expand'); if (e) e.click(); return true;`); await sleep(1000);
    ev(`const t = document.querySelector('.ds-tabs .btn[data-side=files]'); if (t) t.click(); return true;`); await sleep(600);
    p = panel();
    check(p.pin && p.search && p.pins.length >= 1, 'in the expanded view the panel\'s Files tab has the pin button, the search box and the pinned folders', JSON.stringify({ pin: p.pin, search: p.search, pins: p.pins.length }));
    typeIn('engine');
    p = await until(`const f = window.__f(); return { ok: f && f.count && /match/.test(f.count), f };`, 'the matches in the dialog', 15000).then((r) => r.f);
    check(p.rows.length >= 2, 'and the search works there', p.rows.join());
    shot('08-expanded-1000-light.png');
    clearBox(); await sleep(400);
    ev(`const x = document.querySelector('.dlg-close'); if (x) x.click(); return true;`); await sleep(700);

    // ---- 15. the phone: signed in at its own address, the same pins
    VP = PHONE;
    axi('open', 'about:blank');
    axi('emulate', '--viewport', PHONE, '--color-scheme', 'light');
    axi('open', tailnetPage); await sleep(1200);
    run(`await page.click('#p'); await page.type(${JSON.stringify(passcode)}); await page.click('#b');`);
    await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0 };`, 'the reader after the sign-in', 30000);
    await openPage(tailnetPage, PHONE);
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1200);
    await until(`return { ok: document.querySelectorAll('.ghead').length > 0 };`, 'the groups', 20000);
    installPanel(); installLum();
    toView('folder'); await sleep(1500);
    p = panel();
    let g = geo();
    check(g.vw === 390 && !g.over, 'on a 390 px touch screen at the phone\'s address, with no sideways scroll', JSON.stringify(g));
    check(p.pins.map((x) => x.name).join() === 'engines' && p.pins[0].line === '~/lab-projects/alpha-research/docs/engines', 'the pin made at the computer is on the phone: one list, the server\'s', JSON.stringify(p.pins));
    shot('09-phone-pins-390-light.png');
    clickPin('engines'); await sleep(1200);
    p = panel();
    check(p.path === '~/lab-projects/alpha-research/docs/engines/' && p.pin.pressed === 'true', 'one tap opens it on the phone', JSON.stringify({ path: p.path, pin: p.pin }));
    clickRow('Go up to docs'); await sleep(700); clickRow('Go up to alpha-research'); await sleep(700); clickRow('Go up to lab-projects'); await sleep(700);
    clickRow('beta'); await sleep(800);
    clickPinButton(); await sleep(1000);
    p = panel();
    check(p.pins.map((x) => x.name).join() === 'engines,beta' && p.pin.pressed === 'true', 'a pin made on the phone', JSON.stringify(p.pins.map((x) => x.name)));
    check(JSON.stringify(readPins()) === JSON.stringify(['lab-projects/alpha-research/docs/engines', 'lab-projects/beta']), 'is on the server, so it is at the computer', JSON.stringify(readPins()));
    const sizes = ev(`const h = (e) => Math.round(e.getBoundingClientRect().height); const w = (e) => Math.round(e.getBoundingClientRect().width); const q = window.__q; return { rows: Math.min(...q('.fp-browse .frow').map(h)), x: Math.min(...q('.fp-browse .prow-x').map((e) => Math.min(h(e), w(e)))), pin: Math.min(h(q('.bpath-pin')[0]), w(q('.bpath-pin')[0])), box: h(q('.bsearch .qbox')[0]), head: Math.min(...q('.fpins .ghead').map(h)) };`);
    check(sizes.rows >= 44 && sizes.x >= 44 && sizes.pin >= 44 && sizes.box >= 38 && sizes.head >= 44, 'rows, the x, the pin button, the box and the group header are big enough to tap', JSON.stringify(sizes));
    shot('10-phone-pinned-390-light.png');
    clickRow('Go up to lab-projects'); await sleep(700); clickRow('Go up to ' + path.basename(lab.home)); await sleep(800);
    clickRow('lab-docs'); await sleep(800);
    typeIn('engine');
    p = await until(`const f = window.__f(); return { ok: f && f.count && /matches/.test(f.count), f };`, 'the matches on the phone', 20000).then((r) => r.f);
    check(p.rows.join() === '/engine-room@in this folder,/engines@sub-a/deeper' && p.pins.map((x) => x.name).join() === 'engines', 'a search on the phone finds the same, with the pin that matches on top', JSON.stringify({ rows: p.rows, pins: p.pins.map((x) => x.name) }));
    g = geo();
    check(!g.over, 'with no sideways scroll', JSON.stringify(g));
    shot('11-phone-search-390-light.png');
    clickRow('engine-room'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/engine-room/' && p.search.value === '', 'a tap on a match goes into it', JSON.stringify({ path: p.path, search: p.search }));
    viewport(PHONE, 'dark'); await sleep(800);
    shot('12-phone-pinned-390-dark.png');
    clickRow('Go up to lab-docs'); await sleep(700);
    typeIn('engine');
    await until(`const f = window.__f(); return { ok: f && f.count && /matches/.test(f.count) };`, 'the matches', 20000);
    shot('13-phone-search-390-dark.png');
    clearBox(); await sleep(400);
    viewport(PHONE, 'light'); await sleep(500);
    // ---- 16. the phone's front door is the lite page: the same pins and search there
    const liteUrl = new URL('/setup/transcript-reader/out/live/index.html', tailnetPage).href;
    await openPage(liteUrl, PHONE);
    pick('crew-1'); await sleep(1200);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1500);
    await until(`return { ok: document.querySelectorAll('.ghead, .fp-view .btn').length > 0 };`, 'the files on the lite page', 25000);
    installPanel(); installLum();
    toView('folder'); await sleep(1500);
    p = panel();
    check(p.pin && p.search && p.pins.length === 2 && p.pins.map((x) => x.name).join() === 'engines,beta', 'the lite page, the phone\'s front door, has the pin button, the search box and the same pinned folders', JSON.stringify({ pin: p.pin, search: p.search, pins: p.pins.map((x) => x.name) }));
    typeIn('beta');
    p = await until(`const f = window.__f(); return { ok: f && f.pins.length === 1 && f.pinHead === 'Pinned folders that match1', f };`, 'the pin that matches on the lite page', 20000).then((r) => r.f);
    check(p.pins[0].name === 'beta', 'and a search there finds a pinned folder by its name', JSON.stringify(p.pins));
    clearBox(); await sleep(400);
    g = geo();
    check(!g.over, 'with no sideways scroll', JSON.stringify(g));
    shot('14-lite-pins-390-light.png');
    const refused = guardRefusals(log);
    check(refused.length === 0, 'the server logged no refused request on the phone\'s listener during the whole walk', refused.slice(0, 2).join(' | '));
  } finally { /* the lab is stopped by finish */ }
  finish(stop);
})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { if (stopLab) stopLab(); else axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
