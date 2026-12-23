#!/usr/bin/env node
'use strict';

// A passage selected inside an HTML file's frame, in a real WKWebView: the engine of Conn's Reader column and Watch columns (wk-html-comment.swift, compiled here with swiftc).
// By hand, not part of `node --test` (it needs the Swift toolchain and a Mac):
//
//   node setup/transcript-reader/e2e/html-comment-wk-check.js <scratch folder> [screenshots folder]
//
// The reader is the lab of pane_lab.py (made-up logs, a fake Herdr) with the lab HTML files of html-comment-pages.js: nothing real is read or sent. The web view sits in a window that
// is never shown. It runs the lite page (a Watch column) at 330 px in light and dark, the lite page at 390 px and the full page at 1000 px: the file in its sandboxed frame reaches
// nothing of the reader, a passage selected in it (the file selects it when asked: a synthetic selection, as in html-comment-check.js) puts the button under it, the click puts the
// pointer on the message bar, and two comments on the file are one message that names it once. Real touch selection on a phone is the hand check (ROADMAP N83).

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');
const { writePages } = require('./html-comment-pages');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-html-comment-wk-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { check, startLab, finish } = make('reader-html-comment-wk');

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  process.env.LAB_DOCS = '2';
  process.env.LAB_HTML_PAGES = writePages(path.join(folder, 'pages')).slice(0, 2).join(path.delimiter);   // plan.html and second.html
  const { lab, page, port, stop } = await startLab(folder);
  try {
    const binary = path.join(folder, 'wk-html-comment');
    execFileSync('swiftc', ['-O', '-o', binary, path.join(__dirname, 'wk-html-comment.swift')], { stdio: 'inherit', timeout: 600000 });
    const liteUrl = `http://localhost:${port}/setup/transcript-reader/out/live/index.html?conn=1&watch=1#s=${lab.crew[0]}`;
    const phoneUrl = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`;
    for (const [url, w, h, scheme, kind, prefix] of [[liteUrl, 330, 800, 'light', 'lite', 'wk-330-lite'], [liteUrl, 330, 800, 'dark', 'lite', 'wk-330-lite'], [phoneUrl, 390, 844, 'light', 'lite', 'wk-390-lite'], [page, 1000, 900, 'light', 'full', 'wk-1000']]) {
      let out = '';
      let code = 0;
      try { out = execFileSync(binary, [url, shots, String(w), String(h), scheme, kind, prefix], { encoding: 'utf8', timeout: 300000 }); } catch (error) { out = String(error.stdout || '') + String(error.stderr || ''); code = error.status || 1; }
      process.stdout.write(out);
      const failed = (out.match(/^FAIL/gm) || []).length;
      check(code === 0 && failed === 0 && /\d+ passed, 0 failed/.test(out), `WKWebView ${w} px ${scheme} (${kind} page)`, (out.match(/\d+ passed, \d+ failed/) || ['no result'])[0]);
    }
  } catch (error) {
    check(false, 'the run finished', error.message);
  }
  finish(stop);
})();
