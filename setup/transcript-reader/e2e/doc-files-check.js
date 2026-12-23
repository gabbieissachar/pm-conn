#!/usr/bin/env node
'use strict';

// Every file in the Documents view, and code as code, in a real browser (chrome-devtools-axi, real clicks), against a lab copy of the reader on its own port with a fake Herdr (never a real pane, never
// the owner's server; the folders are the lab's own home). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-files-check.js <scratch folder> [screenshots folder]
//
// the owner, 2026-12-03. The lab (pane_lab.py, LAB_DOCS=2) has
// two Markdown files and an HTML page that crew-1's latest reply names, in ~/lab-docs/; the check adds a tree around them that no message names: a folder of source files of many kinds, plain text of
// many kinds, a binary file, a file over the size limit, and files that may hold secrets. It checks:
//   - Files > Folder lists every file (the same rows: name, changed time, size), with an icon for each kind, and counts them;
//   - a source file opens as code: its language by name, colours (highlighter classes), one line number per line, the whole file, Copy that copies exactly the file, a long line that scrolls inside the
//     box and never the page, the address `#s=<conversation>&d=<id>`, the header's buttons, and the file joining the conversation's groups;
//   - a text file opens as plain text (monospace, line numbers, Copy, no colours), CRLF and an empty file included;
//   - a binary file, a file over 2 MB and a file that may hold secrets each open as a note that says why (Open in editor and Copy path in the header, nothing else), and the server never returns the
//     contents of a secret file (asked straight, by the page's own token);
//   - the expanded view, a 390 px touch screen (the numbers stay while a long line scrolls), light and dark (every colour reads at 4.5 to 1 or better), and no request loop.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_DOCS = process.env.LAB_DOCS || '2';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-files-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-files-check');

const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const clickSel = (selector) => run(`await page.click(${JSON.stringify(selector)});`);
const shot = (name) => axi('screenshot', path.join(shots, name));
let VP = '1000x900x1';
const scheme = (name) => axi('emulate', '--viewport', VP, '--color-scheme', name);
const viewport = (vp, name = 'light') => { VP = vp; scheme(name); };
const idOf = (real) => crypto.createHash('sha1').update(real).digest('hex').slice(0, 10);
// The page hashes what a code box holds (a long text does not come back through the browser tool whole): the same 32-bit hash here, to tell whether the box holds exactly this text.
const fnv = (s) => { let h = 0x811c9dc5; for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 0x01000193) >>> 0; } return h; };
const holds = (f, text) => Boolean(f) && f.len === text.length && f.hash === fnv(text);

// ------------------------------------------------------------------------------------------------ what is in the lab
const PYTHON = `#!/usr/bin/env python3
"""A small tool: it counts the words in the files it is given."""
import os
import sys
from dataclasses import dataclass

LIMIT = 1_000  # most files read
LONG = "${'a long line that must scroll inside the box and never the page '.repeat(12).trim()}"


@dataclass
class Count:
    path: str
    words: int = 0

    def add(self, text: str) -> "Count":
        self.words += len(text.split())
        return self


def count(path: str) -> Count:
    with open(path, encoding="utf-8") as handle:
        return Count(path).add(handle.read(LIMIT * 1024))


def main(argv: list[str]) -> int:
    results = [count(p) for p in argv if os.path.isfile(p)]
    for r in sorted(results, key=lambda c: -c.words):
        print(f"{r.words:>8}  {r.path}")
    return 0 if results else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
`;
const SOURCES = {
  'tools.py': PYTHON,
  'app.tsx': 'import React from "react";\n\nexport const Greeting = ({ name }: { name: string }) => {\n  const [n, setN] = React.useState<number>(0); // clicks\n  return <button onClick={() => setN(n + 1)}>Hello, {name} ({n})</button>;\n};\n',
  'build.sh': '#!/bin/bash\nset -euo pipefail\n\n# build every package\nfor dir in packages/*; do\n  echo "building ${dir}"\n  (cd "$dir" && npm run build --if-present)\ndone\n',
  Makefile: '.PHONY: all test\n\nall: build\n\nbuild:\n\t@echo building\n\ntest: build\n\tnode --test\n',
  Dockerfile: 'FROM node:22-slim\nWORKDIR /app\nCOPY package*.json ./\nRUN npm ci --omit=dev\nCOPY . .\nCMD ["node", "server.js"]\n',
  'config.toml': '# the settings\n[server]\nport = 8768\nname = "reader"\nopen = true\n\n[limits]\ntext_mb = 2\n',
  'data.json': '{\n  "name": "lab",\n  "count": 3,\n  "tags": ["a", "b"],\n  "nested": { "ok": true, "none": null }\n}\n',
  'style.scss': '$brand: #1f5fd1;\n\n.card {\n  color: $brand; // blue\n  &:hover { color: darken($brand, 10%); }\n}\n',
  'Main.swift': 'import Foundation\n\nstruct Point { let x: Int; let y: Int }\n\nfunc distance(_ a: Point, _ b: Point) -> Double {\n    // straight line\n    return Double((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()\n}\n',
  'query.sql': "-- the busiest folders\nSELECT folder, COUNT(*) AS files\nFROM documents\nWHERE kind = 'code' AND size > 1024\nGROUP BY folder\nORDER BY files DESC;\n",
};
const LANGUAGES = { 'tools.py': 'Python', 'app.tsx': 'TSX', 'build.sh': 'Shell', Makefile: 'Makefile', Dockerfile: 'Dockerfile', 'config.toml': 'TOML', 'data.json': 'JSON', 'style.scss': 'SCSS', 'Main.swift': 'Swift', 'query.sql': 'SQL' };
const SECRET = 'API_TOKEN=s3cr3t-lab-value-never-shown\n';
const NOTES = 'Plain notes.\n\nSecond paragraph, with a tab:\tend.\nA <b>tag</b> & an entity &amp; stay as typed.\n';
const CRLF = 'first line\r\nsecond line\r\n\r\nfourth line, after a blank one\r\n';

// ------------------------------------------------------------------------------------------------ helpers run in the page
const HELPERS = [
  `window.__rows = (box) => box ? [...box.querySelectorAll('.frow')].map((r) => (r.classList.contains('up') ? '^' : r.classList.contains('dir') ? '/' : '') + r.querySelector('.nm').textContent + (r.getAttribute('aria-current') === 'true' ? '*' : '')) : [];
   window.__vis = (s) => [...document.querySelectorAll(s)].filter((e) => e.offsetParent !== null);
   window.__fnv = (s) => { let h = 0x811c9dc5; for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 0x01000193) >>> 0; } return h; }; return true;`,
  `window.__panel = () => { const box = window.__vis('.fp-browse')[0], t = box && box.querySelector('.bpath-text');
     return { view: window.__vis('.fp-view .btn').map((b) => b.textContent + (b.getAttribute('aria-pressed') === 'true' ? '*' : '')), path: t ? t.textContent : null,
       count: box && box.querySelector('.fp-count') ? box.querySelector('.fp-count').textContent : null, rows: window.__rows(box) }; }; return true;`,
  `window.__fileA = () => { const d = window.__vis('.filedoc')[0]; if (!d) return null; const bar = d.querySelector('.filebar'), box = d.querySelector('.filebox'), gut = d.querySelector('.fgut'), code = d.querySelector('code'), note = d.querySelector('.filenote');
     return { lang: bar && bar.querySelector('.flang').textContent, meta: bar && bar.querySelector('.fmeta').textContent, copy: bar && bar.querySelector('.fcopy').textContent, numbers: gut ? gut.textContent.split('\\n').length : 0, lastNumber: gut ? gut.textContent.split('\\n').pop() : null,
       text: code && code.textContent.length <= 3000 ? code.textContent : null, len: code ? code.textContent.length : 0, hash: code ? window.__fnv(code.textContent) : 0, spans: d.querySelectorAll('[class^="hljs-"], [class*=" hljs-"]').length, note: note ? note.textContent : null, box: Boolean(box) }; }; return true;`,
  `window.__fileB = () => { const d = window.__vis('.filedoc')[0], box = d.querySelector('.filebox'), gut = d.querySelector('.fgut'), src = d.querySelector('.fsrc'), code = d.querySelector('code');
     return { scrolls: box ? box.scrollWidth > box.clientWidth : false, gutH: gut ? Math.round(gut.getBoundingClientRect().height) : 0, srcH: src ? Math.round(src.getBoundingClientRect().height) : 0, lineH: code ? parseFloat(getComputedStyle(code).lineHeight) : 0,
       pageOver: document.documentElement.scrollWidth > innerWidth, vw: innerWidth }; }; window.__file = () => { const a = window.__fileA(); return a && { ...a, ...window.__fileB() }; }; return true;`,
  `window.__select = (needle) => { const code = document.querySelector('.filedoc code'), at = code.textContent.indexOf(needle), walk = document.createTreeWalker(code, NodeFilter.SHOW_TEXT); let n, pos = 0, a = null, b = null;
     while ((n = walk.nextNode())) { const len = n.nodeValue.length; if (!a && at < pos + len) a = [n, at - pos]; if (!b && at + needle.length <= pos + len) { b = [n, at + needle.length - pos]; break; } pos += len; }
     const r = document.createRange(); r.setStart(a[0], a[1]); r.setEnd(b[0], b[1]); const s = getSelection(); s.removeAllRanges(); s.addRange(r); return s.toString(); }; return true;`,
  `window.__drafts = () => { const out = [], walk = (o) => { if (o && typeof o === 'object') { if (typeof o.pointer === 'string' && /Re the file/.test(o.pointer)) out.push(o.pointer); Object.values(o).forEach(walk); } };
     for (const k of Object.keys(localStorage)) { try { walk(JSON.parse(localStorage.getItem(k))); } catch (e) { /* not json */ } } return out; }; return true;`,
  `window.__header = () => window.__vis('#controls .btn, .dlg-head .btn').map((b) => b.textContent.replace(/\\s+/g, ' ').trim()); return true;`,
  `const lum = c => { const [r, g, b] = c.match(/[\\d.]+/g).slice(0, 3).map(Number).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
   window.__ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); }; return true;`,
  `window.__colours0 = (box, bg) => { const out = {};
     for (const e of box.querySelectorAll('[class*="hljs-"]')) { const k = e.className.replace(/\\s+/g, '.'); if (out[k] === undefined) out[k] = Math.round(window.__ratio(getComputedStyle(e).color, bg) * 10) / 10; }
     out.plain = Math.round(window.__ratio(getComputedStyle(box.querySelector('code')).color, bg) * 10) / 10;
     const g = box.querySelector('.fgut'); if (g) out.numbers = Math.round(window.__ratio(getComputedStyle(g).color, getComputedStyle(g).backgroundColor) * 10) / 10; return out; }; return true;`,
  `window.__colours = () => { const box = document.querySelector('.filebox'); if (!box) return null; const out = window.__colours0(box, getComputedStyle(box).backgroundColor);
     const b = document.querySelector('.filebar'); out.bar = Math.round(window.__ratio(getComputedStyle(b.querySelector('.fmeta')).color, getComputedStyle(document.querySelector('.filedoc')).backgroundColor) * 10) / 10; return out; }; return true;`,
];
const installHelpers = () => HELPERS.forEach((code) => ev(code));
const ready = () => { if (!ev('return typeof window.__file === "function" && typeof window.__colours === "function";')) installHelpers(); };
const panel = () => { ready(); return ev('return window.__panel();'); };
const file = () => { ready(); return ev('return window.__file();'); };
const header = () => { ready(); return ev('return window.__header();'); };
const rowSel = (words) => { const i = ev(`const rows = window.__vis('.fp-browse .frow'); const at = rows.findIndex((r) => r.querySelector('.nm').textContent === ${JSON.stringify(words)}); if (at < 0) return -1; rows[at].setAttribute('data-hit', '1'); return at;`); return i < 0 ? null : '.fp-browse .frow[data-hit="1"]'; };
const clearHit = () => ev(`document.querySelectorAll('[data-hit]').forEach((e) => e.removeAttribute('data-hit')); return true;`);
const clickRow = (words) => { const sel = rowSel(words); if (!sel) throw new Error('no row ' + words); clickSel(sel); clearHit(); };
const toView = (key) => { ev(`const b = window.__vis('.fp-view .btn').find((x) => x.dataset.view === ${JSON.stringify(key)}); if (!b) return false; b.setAttribute('data-hit', '1'); return true;`); clickSel('.fp-view .btn[data-hit="1"]'); clearHit(); };
const asks = () => ev(`return performance.getEntriesByType('resource').filter((r) => /dir-list|text-open|dir-open/.test(r.name)).length;`);
// A file opened from the folder: clicked, then waited for until the view shows it (a code box or a note, or Opening... gone) and the row is marked as the open file.
const openFile = async (name) => {
  clickRow(name);
  await until(`const cur = document.querySelector('.fp-browse .frow[aria-current="true"] .nm'); const d = window.__vis ? window.__vis('.filedoc')[0] : document.querySelector('.filedoc'); return { ok: Boolean(cur && cur.textContent === ${JSON.stringify(name)} && d && !document.querySelector('.docpane .empty')) };`, 'the file ' + name, 12000);
  await sleep(250);
};
const addressNow = () => ev(`return location.hash;`);

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, stop } = await startLab(folder);
  const docs = path.join(lab.home, 'lab-docs');
  const src = path.join(docs, 'src');
  try {
    fs.mkdirSync(src, { recursive: true });
    for (const [name, text] of Object.entries(SOURCES)) fs.writeFileSync(path.join(src, name), text);
    fs.writeFileSync(path.join(docs, 'notes.txt'), NOTES);
    fs.writeFileSync(path.join(docs, 'crlf.txt'), CRLF);
    fs.writeFileSync(path.join(docs, 'empty.txt'), '');
    fs.writeFileSync(path.join(docs, 'rows.csv'), 'name,size\nnotes.txt,52\ncrlf.txt,60\n');
    fs.writeFileSync(path.join(docs, 'server.log'), Array.from({ length: 300 }, (_, i) => `2026-12-03 10:${String(i % 60).padStart(2, '0')}:00 INFO request ${i} served`).join('\n') + '\n');
    fs.writeFileSync(path.join(docs, '.gitignore'), 'node_modules\nout/\n.DS_Store\n');
    fs.writeFileSync(path.join(docs, 'README'), 'A file with no extension.\n');
    fs.writeFileSync(path.join(docs, '.env.example'), 'API_TOKEN=\n');
    fs.writeFileSync(path.join(docs, '.env'), SECRET);
    fs.writeFileSync(path.join(docs, 'server.pem'), SECRET);
    fs.writeFileSync(path.join(docs, 'credentials.md'), '# Credentials\n\n' + SECRET);   // a Markdown name, and a name on the list
    fs.writeFileSync(path.join(docs, 'blob.bin'), Buffer.concat([Buffer.from('BIN'), Buffer.from([0, 1, 2, 3, 255, 254]), Buffer.alloc(64, 7)]));
    fs.writeFileSync(path.join(docs, 'huge.log'), 'x'.repeat(2 * 1024 * 1024 + 1));
    fs.mkdirSync(path.join(lab.home, '.ssh'), { recursive: true });
    fs.writeFileSync(path.join(lab.home, '.ssh', 'config'), 'Host lab\n  HostName example.invalid\n');

    await openPage(page, '1000x900x1');
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(900);
    await until(`return { ok: document.querySelectorAll('.ghead').length > 0 };`, 'the groups', 20000);
    installHelpers();
    scheme('light'); await sleep(500);
    const session = ev(`return (document.querySelector('select[name=session]') || {}).value || '';`);

    // ---- 1. Folder lists every file
    toView('folder'); await sleep(1000);
    let p = panel();
    const WANT = ['.env', '.env.example', '.gitignore', 'README', 'blob.bin', 'crlf.txt', 'empty.txt', 'huge.log', 'rows.csv', 'server.log', 'server.pem', 'notes.txt', 'sketch.html', 'notes-1.md', 'notes-2.md'];
    const names = p.rows.map((r) => r.replace(/^[\^/]/, '').replace(/\*$/, ''));
    check(WANT.every((n) => names.includes(n)) && names.includes('src'), 'Files > Folder lists every file in the folder: text, binary, secret and big ones too, beside the folders', JSON.stringify(names));
    check(p.path === '~/lab-docs/' && /1 folder, 15 files|1 folder, 1\d files/.test(p.count), 'and the count line counts them all', p.count);
    const icons = ev(`const kind = {}; for (const r of window.__vis('.fp-browse .frow')) { const i = r.querySelector('.ic'); if (i && i.dataset.kind) kind[r.querySelector('.nm').textContent] = i.dataset.kind + ':' + i.textContent; } return kind;`);
    check(icons['notes.txt'] === 'text:≡' && icons['blob.bin'] === 'binary:◌' && icons['.env'] === 'secret:⊘' && icons['notes-1.md'] === 'md:▤' && icons['sketch.html'] === 'html:◧', 'each kind of file has its own icon', JSON.stringify(icons));
    const row = ev(`const r = window.__vis('.fp-browse .frow').find((x) => x.querySelector('.nm').textContent === 'notes.txt'); return r.querySelector('.sb').textContent;`);
    check(/^changed .* · 1 KB$/.test(row), 'with the same row as ever: name, when it changed, how big', row);
    shot('01-folder-all-files-1000-light.png');

    // ---- 2. a Python file opens as code
    clickRow('src'); await sleep(900);
    p = panel();
    check(p.path === '~/lab-docs/src/' && p.rows.includes('tools.py') && p.rows.includes('Makefile') && p.rows.includes('Dockerfile') && p.count === '10 files', 'down into a folder of source files: all ten are listed', JSON.stringify({ path: p.path, count: p.count }));
    const before = asks();
    await openFile('tools.py');
    ready();
    let f = file();
    const py = SOURCES['tools.py'];
    const pyLines = py.split('\n').length - 1;
    check(f && f.lang === 'Python' && f.spans > 20, 'a click on a .py file opens it as code: Python, with colours (highlighter classes on the words)', JSON.stringify({ lang: f && f.lang, spans: f && f.spans }));
    check(holds(f, py), 'the whole file is in the box, exactly as it is on disk', JSON.stringify({ got: f.len, want: py.length }));
    check(f.numbers === pyLines && f.lastNumber === String(pyLines) && /^\d+ lines · \d+ KB$/.test(f.meta), 'one line number per line, and the bar says how many lines and how big', JSON.stringify({ numbers: f.numbers, lines: pyLines, meta: f.meta }));
    check(Math.abs(f.gutH - f.srcH) <= 1 && Math.abs(f.srcH - f.lineH * pyLines - 20) <= 2, 'the numbers and the lines are the same height, so each number sits beside its line', JSON.stringify({ gut: f.gutH, src: f.srcH, line: f.lineH, lines: pyLines }));
    const buttons = header();
    check(['Message about this file', 'Open in editor', 'Copy path'].every((b) => buttons.some((x) => x.startsWith(b))), 'the header has Message about this file, Open in editor and Copy path as for any file', JSON.stringify(buttons));
    const hash = await addressNow();
    check(hash.includes('s=') && hash.includes('d=' + idOf(path.join(src, 'tools.py'))), 'the address names the conversation and the document: #s=<session>&d=<id>', hash);
    check(asks() - before <= 3, 'opening a file asks the server a few times (choose, read), not in a loop', `${asks() - before}`);
    shot('02-python-1000-light.png');

    // ---- 3. Copy copies exactly the file
    ev(`window.__copied = null; Object.defineProperty(navigator.clipboard, 'writeText', { configurable: true, value: async (t) => { window.__copied = t; } }); return true;`);
    clickSel('.filedoc .fcopy');
    const label = ev(`return document.querySelector('.filedoc .fcopy').textContent;`);
    await sleep(300);
    const copied = ev(`return window.__copied;`);
    check(copied === py, 'Copy copies exactly the source (not the line numbers, not the colours)', JSON.stringify({ got: copied && copied.length, want: py.length }));
    check(label === 'Copied', 'and the button says so', label);

    // ---- 3b. a comment on a passage names the file and the lines it is on
    // The browser tool cannot drag a selection through text, so the words are selected by the page's own selection API and the mouse-up a drag ends with is sent where it would land (the page draws the button on it).
    ev(`window.__select('import'); document.querySelector('.filedoc code').dispatchEvent(new MouseEvent('mouseup', { bubbles: true })); return true;`); await sleep(500);   // the keyword "import", on line 3
    const floating = ev(`const f = document.getElementById('float-comment'); return { shown: !f.hidden, picked: getSelection().toString() };`);
    check(floating.shown && floating.picked === 'import', 'a word selected in the code offers Comment on this', JSON.stringify(floating));
    ev(`document.getElementById('float-comment').setAttribute('data-hit', '1'); return true;`);
    clickSel('#float-comment[data-hit="1"]'); await sleep(600);
    let drafts = ev(`return window.__drafts();`);
    check(drafts.length === 1 && /Re the file .*\/lab-docs\/src\/tools\.py, section "line 3", the part "import": $/.test(drafts[0]), 'and the comment names the file, the line and the word', JSON.stringify(drafts));
    ev(`window.__select('@dataclass\\nclass Count:'); const b = [...document.querySelectorAll('#controls .btn')].find((x) => x.textContent === 'Message about this file'); b.setAttribute('data-hit', '1'); return true;`);
    clickSel('#controls .btn[data-hit="1"]'); await sleep(600);
    drafts = ev(`return window.__drafts();`);
    check(drafts.length === 1 && /section "lines 11 to 12", the part "@dataclass class Count:": $/.test(drafts[0]), 'Message about this file with several lines selected names the lines (11 to 12) and the words', JSON.stringify(drafts));
    shot('03b-comment-1000-light.png');

    // ---- 4. a long line scrolls inside the box, never the page
    const wide = ev(`const b = document.querySelector('.filebox'); return { scrolls: b.scrollWidth > b.clientWidth, extra: b.scrollWidth - b.clientWidth, page: document.documentElement.scrollWidth > innerWidth };`);
    check(wide.scrolls && wide.extra > 100 && !wide.page, 'a long line scrolls sideways inside the code box and the page does not', JSON.stringify(wide));
    ev(`document.querySelector('.filebox').scrollLeft = 200; return true;`); await sleep(200);
    const stuck = ev(`const b = document.querySelector('.filebox').getBoundingClientRect(), g = document.querySelector('.fgut').getBoundingClientRect(); return { box: Math.round(b.left), gut: Math.round(g.left) };`);
    check(Math.abs(stuck.box - stuck.gut) <= 1, 'the line numbers stay in view while the line scrolls', JSON.stringify(stuck));
    shot('03-python-scrolled-1000-light.png');
    ev(`document.querySelector('.filebox').scrollLeft = 0; return true;`);

    // ---- 5. every language the page was asked for is coloured in a real browser
    const missing = [];
    for (const name of Object.keys(LANGUAGES)) {
      await openFile(name);
      const g = file();
      if (!g || g.lang !== LANGUAGES[name] || g.spans < 1 || !holds(g, SOURCES[name])) missing.push(`${name}: ${g ? g.lang + '/' + g.spans : 'nothing'}`);
    }
    check(missing.length === 0, 'a file of each kind (.tsx .sh Makefile Dockerfile .toml .json .scss .swift .sql) opens with its language named and its words coloured', missing.join('; '));
    await openFile('Dockerfile'); shot('04-dockerfile-1000-light.png');
    await openFile('app.tsx'); shot('05-tsx-1000-light.png');

    // ---- 6. plain text
    clickRow('Go up to lab-docs'); await sleep(900);
    await openFile('notes.txt');
    f = file();
    check(f && f.lang === 'Plain text' && f.spans === 0 && holds(f, NOTES) && f.numbers === NOTES.split('\n').length - 1, 'a .txt file opens as plain text: monospace, line numbers, the whole file, no colours', JSON.stringify({ lang: f && f.lang, spans: f && f.spans, numbers: f && f.numbers }));
    check(f.text.includes('<b>tag</b> & an entity &amp;'), 'and what looks like markup stays as typed', f.text);
    shot('06-text-1000-light.png');
    ev(`window.__copied = null; return true;`);
    clickSel('.filedoc .fcopy'); await sleep(400);
    check(ev(`return window.__copied;`) === NOTES, 'Copy copies exactly the text', '');
    // A file changed on disk and chosen again shows what is on disk now; one that became binary is a note, and one that is text again is text again.
    const CHANGED = 'changed on disk\nafter it was opened\n';
    const isShown = (text) => `const d = window.__vis('.filedoc')[0], c = d && d.querySelector('code'); return { ok: Boolean(c && window.__fnv(c.textContent) === ${fnv(text)}) };`;
    fs.writeFileSync(path.join(docs, 'notes.txt'), CHANGED);
    clickRow('notes.txt');
    await until(isShown(CHANGED), 'the changed text', 8000);
    check(holds(file(), CHANGED) && file().numbers === 2, 'a file changed on disk and chosen again in the folder shows what is on disk now', '');
    fs.writeFileSync(path.join(docs, 'notes.txt'), Buffer.from([0, 1, 2, 3]));
    clickRow('notes.txt');
    await until(`const n = window.__vis('.filedoc .filenote')[0]; return { ok: Boolean(n && /not text/.test(n.textContent)) };`, 'the note for a file that became binary', 8000);
    f = file();
    check(f && f.note && !f.box && ev(`return window.__vis('.fp-browse .frow[aria-current="true"] .ic')[0].dataset.kind;`) === 'text', 'a text file that became binary is a note (the row keeps its icon until the folder is read again)', JSON.stringify(f && f.note));
    fs.writeFileSync(path.join(docs, 'notes.txt'), NOTES);
    clickRow('notes.txt');
    await until(isShown(NOTES), 'the text again', 8000);
    check(holds(file(), NOTES) && file().lang === 'Plain text', 'and when it is text again it is shown as text again', '');
    await openFile('crlf.txt');
    f = file();
    ev(`window.__copied = null; return true;`); clickSel('.filedoc .fcopy'); await sleep(400);
    check(f.numbers === 4 && holds(f, 'first line\nsecond line\n\nfourth line, after a blank one\n') && ev(`return window.__copied;`) === CRLF, 'a file with Windows line ends has one number per line, and Copy keeps its own line ends', JSON.stringify({ numbers: f.numbers, copied: ev(`return window.__copied;`) }));
    await openFile('empty.txt');
    f = file();
    check(f && f.numbers === 0 && ev(`return Boolean(document.querySelector('.filebox .fempty'));`) && /^0 lines · 0 bytes$/.test(f.meta), 'an empty file says it is empty', JSON.stringify(f));
    for (const [name, lines] of [['rows.csv', 3], ['.gitignore', 3], ['README', 1], ['.env.example', 1], ['server.log', 300]]) {
      await openFile(name);
      f = file();
      check(f && f.lang === 'Plain text' && f.numbers === lines && f.spans === 0, `${name} opens as plain text, ${lines} line${lines === 1 ? '' : 's'}`, JSON.stringify({ lang: f && f.lang, numbers: f && f.numbers, panel: panel().rows.filter((r) => r.endsWith('*')), view: f ? undefined : ev(`return document.querySelector('.docpane') ? document.querySelector('.docpane').innerText.slice(0, 160) : 'no pane';`) }));
    }

    // ---- 7. files that cannot be shown: a note that says why, and nothing else
    const NOTE = { 'blob.bin': /not text/, 'huge.log': /just over the 2\.0 MB/, '.env': /may hold secrets/, 'server.pem': /may hold secrets/, 'credentials.md': /may hold secrets/ };
    for (const [name, words] of Object.entries(NOTE)) {
      await openFile(name);
      f = file();
      const buttonsHere = header();
      check(f && f.note && words.test(f.note) && !f.box && f.lang === null, `${name} opens as a note that says why, with no code box`, JSON.stringify({ note: f && f.note, box: f && f.box }));
      check(['Open in editor', 'Copy path'].every((b) => buttonsHere.some((x) => x.startsWith(b))), `${name}: the header still has Open in editor and Copy path`, JSON.stringify(buttonsHere));
      if (name === 'blob.bin' || name === '.env') shot(`07-note-${name.replace('.', '')}-1000-light.png`);
    }
    check(!ev(`return document.body.innerText.includes('s3cr3t');`) && ev(`return document.documentElement.outerHTML.includes('s3cr3t');`) === false, 'nothing of a secret file reached the page: not in what is shown, not in the page at all', '');

    // ---- 8. the server's refusal, asked straight with the page's own token (not through the note)
    const envId = idOf(path.join(docs, '.env')), mdId = idOf(path.join(docs, 'credentials.md'));
    ev(`window.__asked = 'asking'; const token = document.querySelector('meta[name="reader-token"]').content; const post = (route, body) => fetch('/api/transcript-reader/' + route, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-transcript-reader-token': token }, body: JSON.stringify(body) }).then(async (r) => r.status + ' ' + (await r.text()));
      Promise.all([post('text-open', { id: ${JSON.stringify(envId)} }), post('md-open', { id: ${JSON.stringify(mdId)} }), post('html-open', { id: ${JSON.stringify(envId)} })]).then((all) => { window.__asked = all; }); return true;`);
    const asked = await until(`return Array.isArray(window.__asked) ? { ok: true, all: window.__asked } : { ok: false };`, 'the answers about the secret files');
    check(asked.all.every((a) => !a.includes('s3cr3t')) && /"kind":"note"/.test(asked.all[0]) && /"why":"secret"/.test(asked.all[0]) && !/"text"/.test(asked.all[0]), 'asked for straight, the server returns no contents of a .env file: text-open answers with a note, never the text', asked.all[0].slice(0, 160));
    check(/^403 /.test(asked.all[1]) && /"code":"secret"/.test(asked.all[1]), 'and md-open refuses a secret file with a Markdown name (credentials.md): 403 secret', asked.all[1].slice(0, 160));
    check(/^404 /.test(asked.all[2]), 'and no other route has the .env file to give', asked.all[2].slice(0, 120));
    const ssh = await (async () => { clickRow('Go up to ' + path.basename(lab.home)); await sleep(900); clickRow('.ssh'); await sleep(900); await openFile('config'); return file(); })();
    check(ssh && /may hold secrets/.test(ssh.note || ''), 'a file under ~/.ssh is listed and opens as a note too', JSON.stringify(ssh && ssh.note));
    shot('08-ssh-1000-light.png');
    clickRow('Go up to home'); await sleep(700); clickRow('lab-docs'); await sleep(800);

    // ---- 9. the opened files join the groups
    toView('groups'); await sleep(900);
    const groupText = ev(`return window.__vis('.ghead').map((g) => g.textContent.replace(/\\s+/g, ' ').trim());`);
    check(groupText.some((t) => /src/.test(t)) && groupText.some((t) => /lab-docs/.test(t)), 'back on Groups, the files opened from the folder are in the conversation\'s groups', groupText.join(' | '));
    const groupIcons = ev(`return Object.fromEntries(window.__vis('.frow').map((r) => [r.querySelector('.nm').textContent.trim(), r.querySelector('.ic').textContent.trim()]));`);
    check(groupIcons['credentials.md'] === '⊘' && groupIcons['server.pem'] === '⊘' && groupIcons['blob.bin'] === '◌' && groupIcons['notes.txt'] === '≡', 'in the groups a file that may hold secrets keeps its own icon (⊘), a binary one its (◌) and a text file its (≡)', JSON.stringify(groupIcons));
    shot('09-groups-1000-light.png');
    toView('folder'); await sleep(700);

    // ---- 10. light and dark: every colour reads
    ev(`return true;`);
    for (const row of ['Go up to home', 'lab-docs', 'src']) { clickRow(row); await sleep(800); }
    await openFile('tools.py');
    installHelpers();
    let c = ev('return window.__colours();');
    check(c && Object.keys(c).length > 6 && Object.values(c).every((r) => r >= 4.5), 'light: the text, every colour of the code, the line numbers and the bar read against their backgrounds (WCAG AA)', JSON.stringify(c));
    viewport('1000x900x1', 'dark'); await sleep(700);
    c = ev('return window.__colours();');
    check(c && Object.keys(c).length > 6 && Object.values(c).every((r) => r >= 4.5), 'dark: the same', JSON.stringify(c));
    shot('10-python-1000-dark.png');
    await openFile('app.tsx'); shot('10b-tsx-1000-dark.png');
    clickRow('Go up to lab-docs'); await sleep(700); await openFile('notes.txt'); shot('10c-text-1000-dark.png');
    await openFile('.env'); shot('10d-note-1000-dark.png');
    viewport('1000x900x1', 'light'); await sleep(500);

    // ---- 11. the expanded view
    clickRow('src'); await sleep(800); await openFile('tools.py');
    ev(`const e = [...document.querySelectorAll('#controls .btn')].find((x) => x.textContent === 'Expand'); if (e) e.click(); return true;`); await sleep(1100);
    const dlg = ev(`const d = document.querySelector('.docshell.expanded .filedoc'); const b = d && d.querySelector('.filebox'); return d ? { box: Boolean(b), w: Math.round(d.getBoundingClientRect().width), lang: d.querySelector('.flang').textContent } : null;`);
    check(dlg && dlg.box && dlg.lang === 'Python' && dlg.w > 500, 'the expanded view shows the code in the dialog, with the width', JSON.stringify(dlg));
    const dlgHeader = header();
    check(dlgHeader.some((b) => /Message/.test(b)) && dlgHeader.some((b) => /Editor|Open in editor/.test(b)) && dlgHeader.some((b) => /Copy path/.test(b)), 'with Message, Editor and Copy path in its header', JSON.stringify(dlgHeader));
    shot('11-expanded-1000-light.png');
    ev(`const x = document.querySelector('.dlg-close'); if (x) x.click(); return true;`); await sleep(700);

    // ---- 12. a phone: 390 px, touch, light and dark
    VP = '390x844x2,mobile,touch';
    await openPage(page, VP);
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(1200);
    installHelpers();
    toView('folder'); await sleep(1000);
    p = panel();
    // On a phone the open file's folder is shown; go down to the source folder, then open the Python file on its own page.
    if (p.path !== '~/lab-docs/') throw new Error('the phone is not on lab-docs: ' + p.path);
    clickRow('src'); await sleep(900);
    check(ev(`return window.__vis('.fp-browse .frow').every((r) => r.getBoundingClientRect().height >= 44);`), 'on a phone every row of the folder is big enough to tap', '');
    shot('12-phone-folder-390-light.png');
    await openFile('tools.py');
    f = file();
    check(f && f.lang === 'Python' && f.spans > 20 && !f.pageOver && f.vw === 390 && f.scrolls, 'on a 390 px phone the code opens on its own page, coloured, the long line scrolls inside the box and the page does not scroll sideways', JSON.stringify(f && { lang: f.lang, spans: f.spans, pageOver: f.pageOver, scrolls: f.scrolls }));
    const touch = ev(`const b = document.querySelector('.filedoc .fcopy').getBoundingClientRect(); return { w: Math.round(b.width), h: Math.round(b.height) };`);
    check(touch.h >= 40 && touch.w >= 40, 'and Copy is big enough to tap', JSON.stringify(touch));
    shot('13-phone-python-390-light.png');
    ev(`document.querySelector('.filebox').scrollLeft = 160; return true;`); await sleep(250);
    const sticky = ev(`const b = document.querySelector('.filebox').getBoundingClientRect(), g = document.querySelector('.fgut').getBoundingClientRect(); return { box: Math.round(b.left), gut: Math.round(g.left), over: document.documentElement.scrollWidth > innerWidth };`);
    check(Math.abs(sticky.box - sticky.gut) <= 1 && !sticky.over, 'the numbers stay while the line scrolls on the phone, and the page still does not move', JSON.stringify(sticky));
    shot('14-phone-python-scrolled-390-light.png');
    viewport('390x844x2,mobile,touch', 'dark'); await sleep(900);
    shot('15-phone-python-390-dark.png');
    c = ev('return window.__colours();');
    check(c && Object.values(c).every((r) => r >= 4.5), 'on the phone in dark mode every colour reads too', JSON.stringify(c));
    viewport('390x844x2,mobile,touch', 'light'); await sleep(600);
    // a note on the phone
    ev(`const f = [...document.querySelectorAll('button')].find((b) => /^‹ Files/.test(b.textContent)); const q = document.getElementById('files-quick'); if (q && !q.hidden) q.click(); else if (f) f.click(); return true;`); await sleep(900);
    clickRow('Go up to lab-docs'); await sleep(800);
    await openFile('blob.bin');
    f = file();
    check(f && f.note && /not text/.test(f.note) && !f.pageOver, 'on the phone a binary file is a note, with no sideways scroll', JSON.stringify(f && { note: f.note, over: f.pageOver }));
    shot('16-phone-note-390-light.png');
    viewport('1000x900x1', 'light'); await sleep(400);

    // ---- 13. nothing loops
    const idle = asks();
    await sleep(6000);
    check(asks() === idle, 'idle, the page does not ask the server again and again (the builds redraw the view every few seconds)', `${asks() - idle} more in 6 s`);
  } finally { /* the lab's own folders stay for a look */ }
  finish(stop);
})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
