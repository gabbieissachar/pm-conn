#!/usr/bin/env node
'use strict';

// A large HTML file opens in the Documents view and alone, in a real browser (chrome-devtools-axi), against a lab copy of the reader on its own port with a fake Herdr (nothing real is
// read, typed or sent). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/html-large-check.js <scratch folder> [screenshots folder]
//
// What the owner met (2026-11-18): a large HTML page showed a blank frame, and Open alone opened nothing either. The file is a 450 KB page that was on disk the whole time. The reader compresses its text answers for a browser that accepts br or
// gzip (compress.js, which every Chrome and Safari does), and the route that shows an HTML file streams the file into the answer with pipe(): a stream longer than the compressor's
// buffer filled it, the wrapper never told the pipe the room was back (its own 'drain' never came), and the answer stopped after its first few kilobytes: the frame stayed blank and
// the tab opened by Open alone never finished loading. A small file fits the buffer, which is why every earlier check of this view passed.
//
// The lab's one HTML page (sketch.html, named by crew-1's latest reply) is made 400 KB of invented text with a marker its script writes. The run opens it in the Documents view
// of the lite page and of the full page, and alone, as a browser does (it sends Accept-Encoding), and requires the whole file to arrive, quickly, and its script to run.
// On the reader before the change the first answer stopped at about 38 KB and none of the three steps finished.

const fs = require('fs');
const path = require('path');
const { make } = require('./axi');

process.env.LAB_DOCS = '3';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-html-large-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, finish, sleep } = make('reader-html-large-check');

const MARKER = 'LARGE-FILE-SCRIPT-RAN';
const bigHtml = () => {
  const rows = [];
  for (let i = 0; i < 4000; i++) rows.push(`<p>Row ${i}: a line of invented text so the file is large, with words to wrap onto a second line in a narrow column.</p>`);
  return `<!doctype html><html><head><meta charset="utf-8"><title>A large page</title><style>body{font-family:sans-serif;margin:16px}</style></head><body><h1 id="top">A large page</h1><p id="mark">script has not run</p>${rows.join('\n')}<script>document.getElementById('mark').textContent = '${MARKER}';</script></body></html>\n`;
};

// An expression that waits inside the page: the tool prints its value like any other (a promise is awaited). Short, because the tool drops long arguments.
function evAsync(expression) {
  if (expression.length > 900) throw new Error(`the expression is ${expression.length} characters long: split it`);
  const line = axi('eval', expression).split('\n').find((l) => l.startsWith('result: '));
  if (!line) throw new Error('no result for: ' + expression);
  let value = JSON.parse(line.slice('result: '.length));
  while (typeof value === 'string') { try { value = JSON.parse(value); } catch (e) { break; } }
  return value;
}

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, port, page, stop } = await startLab(folder);
  try {
    const html = bigHtml();
    fs.writeFileSync(path.join(lab.home, 'lab-docs', 'sketch.html'), html, 'utf8');
    const size = Buffer.byteLength(html);

    // Opens the HTML document of crew-1 in a page's Documents view and reads what the browser got of it.
    const viewIn = async (label, url) => {
      axi('open', 'about:blank'); axi('emulate', '--viewport', '700x900x1');
      axi('open', url); await sleep(4500);
      ev(`document.getElementById('tab-doc').click(); const unfold = [...document.querySelectorAll('button')].find(b => /Unfold all/.test(b.textContent)); if (unfold) unfold.click(); return true;`);
      await sleep(600);
      const clicked = ev(`const row = [...document.querySelectorAll('.frow')].find(b => /[.]html$/.test(b.title)); if (row) row.click(); return Boolean(row);`);
      check(clicked, `${label}: the HTML document is listed and opened`);
      await until(`const f = document.querySelector('.htmlframe iframe'); return { ok: Boolean(f) };`, `${label}: the frame`, 20000);
      // What the browser is given for the frame's address: the whole file, as the frame itself asks for it (a browser sends Accept-Encoding), quickly.
      const got = evAsync(`(async()=>{const u=document.querySelector('.htmlframe iframe').src;const t0=performance.now();const c=new AbortController();setTimeout(()=>c.abort(),15000);try{const r=await fetch(u,{signal:c.signal});const x=await r.text();return {status:r.status,length:x.length,ms:Math.round(performance.now()-t0)}}catch(e){return {error:String(e),ms:Math.round(performance.now()-t0)}}})()`);
      check(!got.error && got.status === 200 && got.length >= size - 200 && got.ms < 5000, `${label}: the whole file arrives (${size} bytes), in under five seconds`, JSON.stringify(got));
      axi('screenshot', path.join(shots, `${label.replace(/\W+/g, '-')}.png`));
      return ev(`return document.querySelector('.htmlbar a.btn') ? document.querySelector('.htmlbar a.btn').href : '';`);
    };

    const liteAlone = await viewIn('lite page', `http://localhost:${port}/setup/transcript-reader/out/live/index.html?conn=1&watch=1#s=${lab.crew[0]}`);
    const fullAlone = await viewIn('full page', page + `#s=${lab.crew[0]}`);
    check(Boolean(liteAlone) && Boolean(fullAlone), 'Open alone has an address in both pages');

    // Open alone: the address in a tab of its own, as the browser loads it. The page is complete and its script ran.
    let alone = null;
    try {
      axi('newpage', fullAlone || liteAlone);
      await sleep(1500);
      alone = ev(`return { ready: document.readyState, mark: (document.getElementById('mark') || {}).textContent || '', height: Math.round(document.documentElement.getBoundingClientRect().height) };`);
    } catch (error) { alone = { error: error.message.slice(0, 160) }; }
    check(alone && !alone.error && alone.ready === 'complete' && alone.mark === MARKER && alone.height > 10000, 'Open alone: the page loads completely in a tab of its own and its script runs', JSON.stringify(alone));
    try { axi('screenshot', path.join(shots, 'open-alone.png')); } catch (e) { /* no page to photograph */ }

    // The file goes away (moved aside): the view says so plainly, with where the reply named it and where the reader looked, and offers no Open alone.
    const sketchPath = path.join(lab.home, 'lab-docs', 'sketch.html');
    fs.renameSync(sketchPath, sketchPath + '.moved');
    axi('open', 'about:blank'); axi('emulate', '--viewport', '700x900x1');
    axi('open', `http://localhost:${port}/setup/transcript-reader/out/live/index.html?conn=2&watch=1#s=${lab.crew[0]}`); await sleep(4500);
    ev(`document.getElementById('tab-doc').click(); const unfold = [...document.querySelectorAll('button')].find(b => /Unfold all/.test(b.textContent)); if (unfold) unfold.click(); return true;`);
    await sleep(600);
    ev(`const row = [...document.querySelectorAll('.frow')].find(b => /[.]html$/.test(b.title)); if (row) row.click(); return Boolean(row);`);
    const missing = await until(`const n = document.querySelector('.htmlnote'); const a = document.querySelector('.htmlbar a.btn'); return { ok: Boolean(n), text: n ? n.textContent : '', aloneHidden: a ? a.hidden : null };`, 'the note for a file that is gone', 20000);
    check(/gone/i.test(missing.text) && missing.text.includes('sketch.html') && missing.text.includes('nothing is there now') && missing.aloneHidden === true, 'a file that is gone says so plainly, where it was named and looked for, with no Open alone', missing.text.slice(0, 260));
    axi('screenshot', path.join(shots, 'file-gone.png'));
  } catch (error) {
    check(false, 'the run finished', error.message);
  } finally {
    finish(stop);
  }
})();
