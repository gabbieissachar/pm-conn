#!/usr/bin/env node
'use strict';

// Files > Folder in the Documents view, in a real browser (chrome-devtools-axi, real clicks), against a lab copy of the reader on its own port with a fake Herdr (never a real pane, never
// the owner's server; the folders listed are the lab's own home). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-folder-check.js <scratch folder> [screenshots folder]
//   DOC_FOLDER_BEFORE=1 node ... doc-folder-check.js <folder> [shots]   (a reader with only the groups: the pictures, and what the Files tab holds)
//
// The lab (pane_lab.py, LAB_DOCS=2) has two markdown files and an HTML page that crew-1's latest reply names, all in ~/lab-docs/; the check adds a small tree around them (a folder with a file
// and a folder in it, a picture, a dot folder and a dot file, a file the reader cannot open) that no message names. It checks: the Files tab keeps its groups as they were and gains Groups | Folder; Folder
// shows the folder the open file is in, with its path, a Go up row and the folders and files; a click goes down into a folder, Go up comes back, the top of the home folder has no way up; a
// click on a file opens it (markdown, a page, a picture) while the folder stays, and it joins the groups; a file opened another way brings its own folder; the choice survives a reload;
// the same on a phone (390 px, touch), in the expanded view's panel, in light and in dark; and that the page asks the server for a folder when it needs one and not in a loop.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_DOCS = process.env.LAB_DOCS || '2';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-folder-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const BEFORE = Boolean(process.env.DOC_FOLDER_BEFORE);
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-folder-check');

const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const clickSel = (selector) => run(`await page.click(${JSON.stringify(selector)});`);
const shot = (name) => axi('screenshot', path.join(shots, name));
let VP = '1000x900x1';
const scheme = (name) => axi('emulate', '--viewport', VP, '--color-scheme', name);
const viewport = (vp, name = 'light') => { VP = vp; scheme(name); };

// What the Files panel shows now: the way switch, the path line, the count line, the rows (kind, words, whether it is the open file) and the document on screen.
const PANEL = [
  `window.__rows = (box) => box ? [...box.querySelectorAll('.frow')].map((r) => (r.classList.contains('up') ? '^' : r.classList.contains('dir') ? '/' : '') + r.querySelector('.nm').textContent + (r.getAttribute('aria-current') === 'true' ? '*' : '')) : [];
   window.__open = () => (document.querySelector('.doc-body h1') || {}).textContent || (document.querySelector('.htmlview') ? 'page' : document.querySelector('.imgview') ? 'picture' : '');
   window.__asks = () => performance.getEntriesByType('resource').filter((r) => /dir-list/.test(r.name)).length; return true;`,
  `window.__panel = () => { const q = (s) => [...document.querySelectorAll(s)].filter((e) => e.offsetParent !== null); const box = q('.fp-browse')[0], t = box && box.querySelector('.bpath-text');
     return { view: q('.fp-view .btn').map((b) => b.textContent + (b.getAttribute('aria-pressed') === 'true' ? '*' : '')), groups: q('.ghead').length, find: q('.fp-filter .qbox').length, path: t ? t.textContent : null, title: t ? t.title : null,
       count: box && box.querySelector('.fp-count') ? box.querySelector('.fp-count').textContent : null, rows: window.__rows(box), open: window.__open() }; }; return true;`,
];
const installPanel = () => PANEL.forEach((code) => ev(code));
const ready = () => { if (!ev('return typeof window.__panel === "function" && typeof window.__rows === "function";')) installPanel(); };
const panel = () => { ready(); return ev('return window.__panel();'); };
const asks = () => { ready(); return ev('return window.__asks();'); };
const geo = () => ev(`return { vw: innerWidth, over: document.documentElement.scrollWidth > innerWidth };`);
// A click on the row with these words in the panel's list, by a real mouse click.
const rowSel = (words) => { const i = ev(`const rows = [...document.querySelectorAll('.fp-browse .frow')].filter((e) => e.offsetParent !== null); const at = rows.findIndex((r) => r.querySelector('.nm').textContent === ${JSON.stringify(words)}); if (at < 0) return -1; rows[at].setAttribute('data-hit', '1'); return at;`); return i < 0 ? null : '.fp-browse .frow[data-hit="1"]'; };
const clickRow = (words) => { const sel = rowSel(words); if (!sel) throw new Error('no row ' + words); clickSel(sel); ev(`document.querySelectorAll('[data-hit]').forEach((e) => e.removeAttribute('data-hit')); return true;`); };
const toView = (key) => { ev(`const b = [...document.querySelectorAll('.fp-view .btn')].find((x) => x.dataset.view === ${JSON.stringify(key)} && x.offsetParent !== null); if (!b) return false; b.setAttribute('data-hit', '1'); return true;`); clickSel('.fp-view .btn[data-hit="1"]'); ev(`document.querySelectorAll('[data-hit]').forEach((e) => e.removeAttribute('data-hit')); return true;`); };
const LUM = [
  `const lum = c => { const [r, g, b] = c.match(/[\\d.]+/g).slice(0, 3).map(Number).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
   window.__ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); }; return true;`,
  `window.__contrast = () => { const out = {}; for (const [k, s] of [['path', '.bpath-text'], ['name', '.fp-browse .frow .nm'], ['up', '.fp-browse .frow.up .nm'], ['count', '.fp-browse .fp-count']]) {
     const e = document.querySelector(s); if (!e) continue; const c = getComputedStyle(e); let bg = c.backgroundColor, n = e;
     while (/rgba\\(.*, 0\\)|transparent/.test(bg) && n.parentElement) { n = n.parentElement; bg = getComputedStyle(n).backgroundColor; }
     out[k] = Math.round(window.__ratio(c.color, bg) * 10) / 10; } return out; }; return true;`,
];
const installLum = () => LUM.forEach((code) => ev(code));

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, stop } = await startLab(folder);
  const docs = path.join(lab.home, 'lab-docs');
  try {
    // A tree around the files the conversation names: nothing in it is named by a message.
    fs.mkdirSync(path.join(docs, 'sub-a', 'deeper'), { recursive: true });
    fs.mkdirSync(path.join(docs, '.hidden-dir'), { recursive: true });
    fs.writeFileSync(path.join(docs, 'sub-a', 'inner.md'), '# Inner file\n\nA file in a folder nobody named.\n');
    fs.writeFileSync(path.join(docs, 'sub-a', 'page.html'), '<!doctype html><title>Page</title><h1>A page in sub-a</h1>');
    fs.writeFileSync(path.join(docs, 'sub-a', 'shot.png'), Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64'));
    fs.writeFileSync(path.join(docs, 'sub-a', 'deeper', 'deep.md'), '# Deep file\n');
    fs.writeFileSync(path.join(docs, 'notes.txt'), 'a text file: listed, and opened as plain text');
    fs.writeFileSync(path.join(docs, '.hidden.md'), '# hidden');
    fs.writeFileSync(path.join(lab.home, 'at-home.md'), '# At home\n');
    fs.mkdirSync(path.join(docs, 'locked'));
    fs.chmodSync(path.join(docs, 'locked'), 0o000);   // a folder that lists as a folder and cannot be read: the way back from a folder that fails

    await openPage(page, '1000x900x1');
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(900);
    await until(`return { ok: document.querySelectorAll('.ghead').length > 0 };`, 'the groups', 20000);
    installPanel(); installLum();
    scheme('light'); await sleep(500);

    // ---- 1. the Files tab as it is
    let p = panel();
    process.stdout.write(`      the Files tab: view=${JSON.stringify(p.view)} groups=${p.groups} find box=${p.find}\n`);
    const groupsBefore = p.groups;
    if (BEFORE) {
      check(p.view.length === 0 && p.groups > 0 && p.find === 1, 'before: the Files tab has its groups and a find box, and no other way to browse', JSON.stringify(p));
      shot('before-01-files-1000-light.png');
      viewport('1000x900x1', 'dark'); await sleep(500); shot('before-02-files-1000-dark.png');
      viewport('390x844x2,mobile,touch', 'light'); await sleep(900);
      ev(`const b = document.querySelector('#controls .btn'); return true;`);
      shot('before-03-phone-390.png');
      return finish(stop);
    }
    check(p.view.join() === 'Groups*,Folder', 'the Files tab gains Groups | Folder, with the groups on', p.view.join());
    check(p.groups === groupsBefore && p.groups > 0 && p.find === 1, 'and the groups, the find box and the type chips are as they were', JSON.stringify({ groups: p.groups, find: p.find }));
    shot('01-groups-1000-light.png');

    // ---- 2. Folder: the folder the open file is in
    const openName = ev(`return (document.querySelector('.doc-body h1') || {}).textContent || '';`);
    toView('folder'); await sleep(900);
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && p.find === 0 && p.path === '~/lab-docs/', 'Folder shows the folder the open file is in, with its path, and the groups\' find box gives way', JSON.stringify({ view: p.view, path: p.path, find: p.find }));
    check(p.title === docs, 'the whole path is the path line\'s tooltip', p.title);
    check(p.rows[0] === '^Go up to ' + path.basename(lab.home), 'the first row is Go up to the folder above (the home folder)', p.rows[0]);
    check(p.rows.slice(1).join() === '/.hidden-dir,/locked,/sub-a,.hidden.md,notes-1.md' + (/Notes 1/.test(openName) ? '*' : '') + ',notes-2.md' + (/Notes 2/.test(openName) ? '*' : '') + ',notes.txt,sketch.html', 'then folders first, then every file: dot names are listed like any other, and so is a .txt (every kind of file is listed since 2026-12-03)', p.rows.join(' | '));
    check(/3 folders, 5 files/.test(p.count), 'and the count line says what is in it', p.count);
    shot('02-folder-1000-light.png');

    // ---- 2b. a folder that cannot be read: it says so, and there is a way back
    clickRow('locked'); await sleep(900);
    p = panel();
    const failed = ev(`const e = document.querySelector('.fp-browse .fp-empty'); const up = document.querySelector('.fp-browse .frow.up'); return { text: e ? e.textContent : '', up: up ? up.querySelector('.nm').textContent : '' };`);
    check(/does not let the reader|gone|not answering|outside|Hidden/i.test(failed.text) && failed.up === 'Back to lab-docs', 'a folder that cannot be read says why, and offers the way back to the folder the person came from', JSON.stringify(failed));
    shot('02b-unreadable-1000-light.png');
    clickRow('Back to lab-docs'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/' && p.rows.includes('/locked'), 'and the way back returns to it', JSON.stringify({ path: p.path, rows: p.rows }));

    // ---- 3. down into a folder, and back up
    clickRow('sub-a'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/' && p.rows.join() === '^Go up to lab-docs,/deeper,inner.md,page.html,shot.png', 'a click on a folder goes down into it, with a Go up row named for the folder it came from', JSON.stringify({ path: p.path, rows: p.rows }));
    shot('03-sub-a-1000-light.png');
    clickRow('deeper'); await sleep(700);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/deeper/' && p.rows.join() === '^Go up to sub-a,deep.md', 'and again', JSON.stringify(p.rows));
    clickRow('Go up to sub-a'); await sleep(700);
    clickRow('Go up to lab-docs'); await sleep(700);
    p = panel();
    check(p.path === '~/lab-docs/', 'Go up comes back up a level at a time', p.path);
    clickRow('Go up to ' + path.basename(lab.home)); await sleep(800);
    p = panel();
    check(p.path === '~/' && !p.rows.some((r) => r[0] === '^') && p.rows.includes('/lab-docs') && p.rows.includes('at-home.md') && p.rows.includes('/.claude'), 'at the top of the home folder there is no way up, and its dot folders (.claude) are listed with the rest', JSON.stringify({ path: p.path, rows: p.rows }));
    shot('04-home-1000-light.png');
    clickRow('.claude'); await sleep(900);
    p = panel();
    check(/^~\/\.claude\/$/.test(p.path) && p.rows[0] === '^Go up to home', 'a click on a dot folder goes down into it, like any other', JSON.stringify({ path: p.path, rows: p.rows.slice(0, 4) }));
    shot('04b-dot-folder-1000-light.png');
    clickRow('Go up to home'); await sleep(700);
    clickRow('lab-docs'); await sleep(700);
    clickRow('.hidden-dir'); await sleep(700);
    p = panel();
    check(p.path === '~/lab-docs/.hidden-dir/' && p.rows.join() === '^Go up to lab-docs', 'and so does a dot folder of the open file\'s own folder (empty here, and the way up is there)', JSON.stringify({ path: p.path, rows: p.rows }));
    clickRow('Go up to lab-docs'); await sleep(700);
    clickRow('.hidden.md'); await sleep(1200);
    p = panel();
    check(p.open === 'hidden' && p.rows.includes('.hidden.md*'), 'a dot file of a kind the reader opens opens', JSON.stringify({ open: p.open, rows: p.rows }));
    clickRow('sub-a'); await sleep(700);

    // ---- 4. a file: it opens, the folder stays, and it joins the groups
    const before = asks();
    clickRow('inner.md'); await sleep(1500);
    p = panel();
    check(p.open === 'Inner file', 'a click on a markdown file opens it in the view', p.open);
    check(p.path === '~/lab-docs/sub-a/' && p.rows.includes('inner.md*'), 'the folder stays, and the open file is marked in it', JSON.stringify({ path: p.path, rows: p.rows }));
    check(asks() === before, 'the page did not ask the server for the folder again to open a file', `${asks() - before} more`);
    shot('05-opened-1000-light.png');
    clickRow('page.html'); await sleep(2000);
    p = panel();
    check(p.open === 'page' && p.rows.includes('page.html*'), 'a page opens in its frame', JSON.stringify({ open: p.open, rows: p.rows }));
    clickRow('shot.png'); await sleep(2000);
    p = panel();
    check(p.open === 'picture' && p.rows.includes('shot.png*'), 'and a picture as a picture', JSON.stringify({ open: p.open, rows: p.rows }));
    clickRow('inner.md'); await sleep(900);

    // ---- 5. the groups gain the files that were opened, and the rest is as it was
    toView('groups'); await sleep(900);
    p = panel();
    const groupText = ev(`return [...document.querySelectorAll('.ghead')].map((g) => g.textContent.replace(/\\s+/g, ' ').trim());`);
    check(p.view.join() === 'Groups*,Folder' && p.groups >= groupsBefore, 'back on Groups, the groups are there', JSON.stringify({ groups: p.groups, before: groupsBefore }));
    check(groupText.some((t) => /sub-a/.test(t)), 'with a group for the folder of the files opened from the list', groupText.join(' | '));
    shot('06-groups-after-1000-light.png');
    toView('folder'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/sub-a/', 'Folder, chosen again, shows the folder of the file on screen', p.path);

    // ---- 6. a file opened another way brings its own folder
    ev(`const sel = document.querySelector('select.crumb-doc, select[name=doc]'); return true;`);
    toView('groups'); await sleep(500);
    ev(`const row = [...document.querySelectorAll('.frow')].find((n) => n.textContent.includes('notes-1.md')); if (row) { row.setAttribute('data-hit', '1'); } return Boolean(row);`);
    const nav = ev(`return Boolean(document.querySelector('.frow[data-hit="1"]'));`);
    if (nav) { clickSel('.frow[data-hit="1"]'); await sleep(900); }
    ev(`document.querySelectorAll('[data-hit]').forEach((e) => e.removeAttribute('data-hit')); return true;`);
    toView('folder'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/' && p.rows.includes('notes-1.md*'), 'a file opened from the groups brings its own folder to Folder', JSON.stringify({ path: p.path, rows: p.rows }));

    // ---- 7. the choice is kept, and the page does not ask in a loop
    const idle = asks();
    await sleep(7000);
    check(asks() === idle, 'idle, the page does not ask the server for the folder again and again (the builds redraw the view every few seconds)', `${asks() - idle} more in 7 s`);
    await openPage(page, '1000x900x1');   // a reload: the page opens on the conversation again, and the Documents view is opened by hand
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(900);
    await until(`return { ok: document.querySelectorAll('.frow').length > 0 || document.querySelectorAll('.ghead').length > 0 };`, 'the files after a reload', 25000);
    installPanel(); installLum();
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && p.path === '~/lab-docs/', 'a reload keeps Folder, on the folder of the open file', JSON.stringify({ view: p.view, path: p.path }));

    // ---- 8. light and dark
    let c = ev('return window.__contrast();');
    check(Object.values(c).every((r) => r >= 4.5), 'light: the path, the names, the Go up row and the count read against their backgrounds (WCAG AA)', JSON.stringify(c));
    viewport('1000x900x1', 'dark'); await sleep(700);
    p = panel();
    c = ev('return window.__contrast();');
    check(Object.values(c).every((r) => r >= 4.5), 'dark: the same', JSON.stringify(c));
    shot('07-folder-1000-dark.png');
    clickRow('sub-a'); await sleep(700); shot('08-sub-a-1000-dark.png'); clickRow('Go up to lab-docs'); await sleep(600);
    viewport('1000x900x1', 'light'); await sleep(500);

    // ---- 9. the expanded view: the panel's Files tab has it too
    ev(`const e = [...document.querySelectorAll('#controls .btn')].find((x) => x.textContent === 'Expand'); if (e) e.click(); return true;`); await sleep(1000);
    ev(`const t = document.querySelector('.ds-tabs .btn[data-side=files]'); if (t) t.click(); return true;`); await sleep(600);
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && p.path === '~/lab-docs/', 'in the expanded view the panel\'s Files tab has Folder too', JSON.stringify({ view: p.view, path: p.path }));
    clickRow('sub-a'); await sleep(700);
    clickRow('inner.md'); await sleep(1200);
    p = panel();
    check(p.open === 'Inner file', 'and a click on a file opens it in the dialog', p.open);
    shot('09-expanded-1000-light.png');
    ev(`const x = document.querySelector('.dlg-close'); if (x) x.click(); return true;`); await sleep(700);

    // ---- 10. a phone
    VP = '390x844x2,mobile,touch';
    await openPage(page, VP);   // a phone is a touch device: the page opens on it, and the Documents tab brings the list of files first
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1200);
    installPanel();
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && p.rows.length > 0, 'on a phone the Files page has Folder, the folder of the open file', JSON.stringify({ view: p.view, path: p.path, rows: p.rows }));
    const g = geo();
    const phoneRow = ev(`const r = [...document.querySelectorAll('.fp-browse .frow')].filter((e) => e.offsetParent !== null).map((e) => Math.round(e.getBoundingClientRect().height)); const v = [...document.querySelectorAll('.fp-view .btn')].filter((e) => e.offsetParent !== null).map((e) => Math.round(e.getBoundingClientRect().height)); const a = document.querySelector('.bpath-again'); return { rows: Math.min(...r), view: Math.min(...v), again: a ? Math.round(a.getBoundingClientRect().height) : 0 };`);
    check(!g.over && phoneRow.rows >= 44 && phoneRow.view >= 40 && phoneRow.again >= 44, 'with no sideways scroll, and rows, the switch and the read-again button big enough to tap', JSON.stringify({ over: g.over, ...phoneRow }));
    shot('10-phone-folder-390-light.png');
    clickRow('sub-a'); await sleep(800);
    clickRow('inner.md'); await sleep(1500);
    p = panel();
    check(p.open === 'Inner file', 'a tap on a file opens it on its own page', p.open);
    shot('11-phone-opened-390-light.png');
    ev(`const f = [...document.querySelectorAll('button')].find((b) => /^‹ Files/.test(b.textContent)); const q = document.getElementById('files-quick'); if (q && !q.hidden) q.click(); else if (f) f.click(); return true;`); await sleep(900);
    p = panel();
    check(p.view.join() === 'Groups,Folder*' && p.path === '~/lab-docs/sub-a/', 'and back to the files, the folder is where it was', JSON.stringify({ view: p.view, path: p.path }));
    viewport('390x844x2,mobile,touch', 'dark'); await sleep(800);
    shot('12-phone-folder-390-dark.png');
    viewport('1000x900x1', 'light'); await sleep(400);
  } finally { try { fs.chmodSync(path.join(docs, 'locked'), 0o755); } catch (e) { /* not made */ } }
  finish(stop);
})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
