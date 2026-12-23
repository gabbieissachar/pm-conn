#!/usr/bin/env node
'use strict';

// A markdown file opened from the Documents view's Files shows the file as it is on disk now, in a real browser (chrome-devtools-axi, real clicks), against a lab copy of the reader on its own port with a
// fake Herdr (never a real pane, never the owner's server; the files are the lab's own). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-stale-check.js <scratch folder> [screenshots folder]
//
// The lab (pane_lab.py, LAB_DOCS=3) has three markdown files and an HTML page that crew-1's latest reply names, all in ~/lab-docs/. A file is opened from the Files list (the groups, then Files > Folder),
// changed on disk by another program with no new message in the conversation (so no new build), and opened again; it must show the file as it is now. Both pages: the full page (out/prototype.html, which
// holds the text of the files a conversation names) and the lite page a Conn Watch column and the phone show (out/live/index.html, which asks the server for a file's text when it is opened).

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

process.env.LAB_DOCS = process.env.LAB_DOCS || '3';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-stale-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-stale-check');
const { execFileSync } = require('child_process');
const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const clickSel = (selector) => run(`await page.click(${JSON.stringify(selector)});`);
const shot = (name) => axi('screenshot', path.join(shots, name));

// The title of the document on screen (its first heading), and the file it is.
const OPEN = `const h = document.querySelector('.doc-body h1'); const on = [...document.querySelectorAll('.frow[aria-current="true"]')].map(r => r.title);
  return { ok: true, title: h ? h.textContent : null, current: on };`;
const shown = () => ev(OPEN);
// The title is what the check changes on disk: "Notes 2" becomes "Notes 2 ROUND-n".
const mark = (n) => `ROUND-${n}`;
let round = 0;
const change = (file) => {
  round += 1;
  const text = fs.readFileSync(file, 'utf8').replace(/^# Notes (\d+)[^\n]*/, `# Notes $1 ${mark(round)}`);
  fs.writeFileSync(file, text);
  const when = new Date(Date.now() + round * 120000); fs.utimesSync(file, when, when);   // never the modification time it had
  return mark(round);
};
// A real click on the Files row of this file (the groups unfold on demand: a closed group is opened first).
const rowSel = (name) => ev(`const rows = [...document.querySelectorAll('.frow')].filter(e => e.offsetParent !== null); const at = rows.findIndex(r => r.title.endsWith('/${name}')); if (at < 0) return { ok: false, rows: rows.map(r => r.title).slice(0, 8) };
  rows[at].setAttribute('data-hit', String(at)); return { ok: true, sel: '[data-hit="' + at + '"]' };`);
const openFromFiles = (name) => {
  let r = rowSel(name);
  if (!r.ok) { ev(`document.querySelectorAll('.ghead').forEach(g => { if (g.getAttribute('aria-expanded') !== 'true') g.click(); }); return true;`); r = rowSel(name); }
  if (!r.ok) throw new Error('no Files row for ' + name + ' ' + JSON.stringify(r.rows));
  clickSel(r.sel);
  ev(`document.querySelectorAll('[data-hit]').forEach(e => e.removeAttribute('data-hit')); return true;`);
};

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, port, stop } = await startLab(folder);
  const docs = path.join(lab.home, 'lab-docs');
  const two = path.join(docs, 'notes-2.md'), three = path.join(docs, 'notes-3.md');
  try {
    for (const [label, address, width] of [['full page', page, '1440x900x1'], ['lite page', `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`, '1440x900x1']]) {
      axi('open', 'about:blank'); axi('emulate', '--viewport', width);
      if (label === 'full page') await openPage(page, width);
      else {
        axi('open', address); await sleep(1500);
        ev(`localStorage.setItem('tr-follow', '0'); return true;`);
        axi('open', 'about:blank'); axi('open', address);
        await until(`return { ok: document.getElementById('main').children.length > 3 };`, 'the lite page');
        await sleep(800);
      }
      if (label === 'full page') pick('crew-1');
      await sleep(900);
      ev(`(document.getElementById('tab-doc') && document.getElementById('tab-doc').offsetParent ? document.getElementById('tab-doc') : document.getElementById('view-doc')).click(); return true;`);
      await sleep(900);
      await until(`return { ok: document.querySelectorAll('.frow').length >= 3 };`, 'the Files list');

      // 1. Open the file from the list; it shows what it has.
      openFromFiles('notes-2.md'); await sleep(1200);
      let s = await until(`const h = document.querySelector('.doc-body h1'); return { ok: !!h && /^Notes 2/.test(h.textContent), title: h && h.textContent };`, 'notes-2 to open');
      check(/^Notes 2( |$)/.test(s.title), `${label}: a file opened from Files shows its text`, JSON.stringify(s));
      shot(`${label.replace(' ', '-')}-1-opened.png`);
      const said = () => ev(`const m = document.querySelector('#controls .summary'); return m ? m.textContent : null;`);
      const saidBefore = said();

      // 2. Another program changes it. No new message, so no new build. Another file is opened, then this one again from the list.
      const m1 = change(two);
      await sleep(5000);   // the page's own poll and any build there is
      openFromFiles('notes-3.md'); await sleep(900);
      openFromFiles('notes-2.md'); await sleep(1500);
      s = shown();
      check(s.title && s.title.includes(m1), `${label}: the file opened again from Files (groups) shows what is on disk now`, `wanted "${m1}" in ${JSON.stringify(s.title)}`);
      shot(`${label.replace(' ', '-')}-2-reopened.png`);
      const saidAfter = said();
      check(saidBefore && saidAfter && saidBefore !== saidAfter, `${label}: the header line's "changed" time is the file's new one`, `${JSON.stringify(saidBefore)} then ${JSON.stringify(saidAfter)}`);

      // 3. Files > Folder.
      const m2 = change(two);
      await sleep(2500);
      ev(`const b = [...document.querySelectorAll('.fp-view .btn')].find(x => x.dataset.view === 'folder' && x.offsetParent !== null); if (b) b.click(); return !!b;`); await sleep(1500);
      const row = ev(`const rows = [...document.querySelectorAll('.fp-browse .frow')].filter(e => e.offsetParent !== null); const at = rows.findIndex(r => r.querySelector('.nm').textContent === 'notes-2.md'); if (at < 0) return { ok: false, n: rows.length }; rows[at].setAttribute('data-hit', 'f'); return { ok: true };`);
      if (row.ok) {
        clickSel('[data-hit="f"]'); await sleep(1800);
        s = shown();
        check(s.title && s.title.includes(m2), `${label}: the file opened from Files > Folder shows what is on disk now`, `wanted "${m2}" in ${JSON.stringify(s.title)}`);
        shot(`${label.replace(' ', '-')}-3-folder.png`);
      } else check(false, `${label}: Files > Folder lists the file`, JSON.stringify(row));

      // 4. The document picker in the header.
      const m3 = change(three);
      await sleep(2000);
      ev(`const sel = document.querySelector('select[name=doc]'); const o = sel && [...sel.options].find(x => /notes-3/.test(x.text)); if (!o) return false; sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
      await sleep(1800);
      s = shown();
      check(s.title && s.title.includes(m3), `${label}: the file chosen in the document picker shows what is on disk now`, `wanted "${m3}" in ${JSON.stringify(s.title)}`);

      // 5. Away from Documents and back: the file on screen is read again.
      ev(`document.getElementById('view-conv').click(); return true;`); await sleep(900);
      const m4 = change(three);
      await sleep(2000);
      ev(`(document.getElementById('tab-doc') && document.getElementById('tab-doc').offsetParent ? document.getElementById('tab-doc') : document.getElementById('view-doc')).click(); return true;`); await sleep(1800);
      s = shown();
      check(s.title && s.title.includes(m4), `${label}: the Documents view entered again shows the open file as it is on disk now`, `wanted "${m4}" in ${JSON.stringify(s.title)}`);
      shot(`${label.replace(' ', '-')}-4-back-in-documents.png`);
      const drawn = s.title;

      // 6. A file that is not on disk any more is not turned into an error: what was drawn stays drawn (the file is moved aside, not removed).
      ev(`const b = [...document.querySelectorAll('.fp-view .btn')].find(x => x.dataset.view === 'groups' && x.offsetParent !== null); if (b) b.click(); return !!b;`); await sleep(900);   // the groups list: the build still lists the file
      fs.renameSync(three, three + '.aside');
      await sleep(1500);
      openFromFiles('notes-2.md'); await sleep(900);
      openFromFiles('notes-3.md'); await sleep(1800);
      s = shown();
      const same = Boolean(s.title) && s.title === drawn;
      check(same, `${label}: a file that is gone from disk still shows what was drawn, not an error`,
        same ? JSON.stringify(s.title) : `wanted ${JSON.stringify(drawn)}, got ${JSON.stringify(s.title)}; the page says ${JSON.stringify(ev("return document.getElementById('main').innerText.replace(/\\s+/g, ' ').slice(0, 260);"))}`);
      shot(`${label.replace(' ', '-')}-5-gone.png`);
      fs.renameSync(three + '.aside', three);
    }
  } finally { finish(stop); }
})().catch((error) => { process.stderr.write(String(error && error.stack || error) + '\n'); process.exit(1); });
