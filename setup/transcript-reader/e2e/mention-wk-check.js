#!/usr/bin/env node
'use strict';

// The @ list of the message box in a real WKWebView, the engine of Conn's Reader column and Watch columns (wk-mention.swift, compiled here with swiftc).
// By hand, not part of `node --test` (it needs the Swift toolchain and a Mac):
//
//   node setup/transcript-reader/e2e/mention-wk-check.js <scratch folder> [screenshots folder]
//
// The reader is the lab of pane_lab.py (made-up logs, a fake Herdr, a fake `fm-session` with 42 registered names): nothing real is read or sent. The web view
// sits in a window that is never shown. It runs the page twice at 1000 px (light, dark) and the lite page (a Watch column) twice at 330 px: the list opens
// above the box inside the window, scrolls, narrows, takes the keys and a click, and is left alone by Shift+Enter and by Enter when no row is to be picked.
// Keys are KeyboardEvents sent to the box (a real key press in WKWebView is the hand check, ROADMAP N56 in Conn).

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_REGISTERED = process.env.LAB_REGISTERED || '30';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-mention-wk-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { check, startLab, finish } = make('reader-mention-wk');

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, port, stop } = await startLab(folder);
  try {
    const binary = path.join(folder, 'wk-mention');
    execFileSync('swiftc', ['-O', '-o', binary, path.join(__dirname, 'wk-mention.swift')], { stdio: 'inherit', timeout: 600000 });
    const lite = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.search}`;
    for (const [url, w, h, scheme, kind, prefix] of [[page, 1000, 900, 'light', 'full', 'wk-1000'], [page, 1000, 900, 'dark', 'full', 'wk-1000'], [lite, 330, 800, 'light', 'lite', 'wk-330-lite'], [lite, 330, 800, 'dark', 'lite', 'wk-330-lite']]) {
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
