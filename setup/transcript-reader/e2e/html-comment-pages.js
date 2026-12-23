'use strict';

// The made-up HTML files of html-comment-check.js (and of anyone who wants the same lab by hand: `node html-comment-pages.js <folder>` writes them into <folder>).
// Not a test. Nothing here is a real document; the example check also adds LAB_SCRIPT to a COPY of a large real one (never to the original).
//
// LAB_SCRIPT is the lab's own hand in the file: a browser driven over the debugging protocol cannot drag a selection (chrome-devtools-axi's drag is an HTML5 drag, and its key
// presses carry no editing commands), so the check asks the file, by a message to it, to select a phrase with the Selection API. The file answers the page with where it put the
// selection (so the check can say where the button belongs), and counts any "reader-html-selection" message that reaches itself (a file opened alone must see none).

const fs = require('fs');
const path = require('path');

const LAB_SCRIPT = `<script id="lab-script">
(function () {
  window.labSelf = 0;
  window.addEventListener('message', function (e) {
    var d = e.data;
    if (d && d.reader === 'reader-html-selection') window.labSelf += 1;
    if (!d || !d.labCommand || e.source !== window.parent) return;
    var say = function (m) { m.labReply = d.labCommand; window.parent.postMessage(m, '*'); };
    if (d.labCommand === 'ping') { var p = document.getElementById('probe'); say({ title: document.title, path: location.pathname, probe: p ? p.textContent : '', y: Math.round(window.scrollY) }); return; }
    if (d.labCommand === 'clear') { window.getSelection().removeAllRanges(); say({ cleared: true }); return; }
    if (d.labCommand === 'scroll') { window.scrollTo(0, d.y); say({ y: Math.round(window.scrollY) }); return; }
    if (d.labCommand !== 'select') return;
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), n, at = -1;
    while ((n = walker.nextNode())) {
      at = n.data.indexOf(d.find);
      if (at >= 0 && n.parentElement && n.parentElement.getClientRects().length) break;
      at = -1;
    }
    if (at < 0) { say({ found: false }); return; }
    if (d.scroll) n.parentElement.scrollIntoView({ block: d.scroll });
    var r = document.createRange(); r.setStart(n, at); r.setEnd(n, at + d.find.length);
    var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
    var b = r.getBoundingClientRect();
    say({ found: true, rect: [b.left, b.top, b.right, b.bottom].map(Math.round), y: Math.round(window.scrollY) });
  });
})();
</script>
`;

const PLAN = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Lab plan</title>
<style>
  body { font: 16px/1.5 system-ui, sans-serif; margin: 0; padding: 20px 24px; max-width: 46rem; color: #1b1f24; background: #fff; }
  h1 { font-size: 28px; margin: 22px 0 8px; } h2 { font-size: 21px; margin: 26px 0 6px; } h3 { font-size: 17px; }
  p { margin: 8px 0; } table { border-collapse: collapse; margin: 12px 0; } td { border: 1px solid #8a8f98; padding: 4px 10px; }
  pre { background: #f3f4f6; padding: 10px; white-space: pre-wrap; font-size: 12px; } button { font: inherit; padding: 4px 10px; }
</style></head>
<body>
<p id="intro">An intro that comes before any heading, so words selected here have no section above them.</p>
<h1 id="h-plan">Plan for the search page</h1>
<p id="p1">The result list moves below the filter row and keeps its scroll position when the keyboard opens, so nobody loses their place.</p>
<h2 id="h-questions">Open questions</h2>
<p id="p2">Which corner shows the Bookmark list first? Engineering confirms the keyboard height before the layout is final.</p>
<h3 id="h-hidden" style="display:none">A hidden heading</h3>
<p id="p3">A paragraph under a heading that is not drawn still belongs to the open questions above it.</p>
<h2 id="h-decisions">Decisions</h2>
<p id="p4">The reading notes block stays as drawn. The large picture stays dropped. The line under the block is removed.</p>
<table><tr><td>Block</td><td>Owner</td></tr><tr><td>Reading notes</td><td>Design</td></tr><tr><td>Bookmarks</td><td>Engineering</td></tr></table>
<h2 id="h-more">More detail</h2>
<p id="p5">A long paragraph so the page scrolls inside its frame. Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.</p>
<p id="p6">Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur. Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.</p>
<div style="height: 900px"></div>
<h2 id="h-end">The end</h2>
<p id="p7">The last paragraph, far below the first screen, to check a comment on a scrolled frame.</p>
<p><button id="forge" type="button">Forge a comment</button> <a id="next" href="second.html">A second page beside this one</a></p>
<pre id="probe">sandbox probe has not run</pre>
<script>
  // What this file's own script can reach: nothing of the reader. Each line says what happened.
  const out = [];
  const tryit = (name, fn) => { try { const v = fn(); out.push(name + ': reached ' + String(v).slice(0, 40)); } catch (e) { out.push(name + ': refused (' + e.name + ')'); } };
  tryit('parent.document', () => parent.document.title);
  tryit('parent.location.href', () => parent.location.href);
  tryit('localStorage', () => localStorage.length);
  tryit('document.cookie', () => document.cookie);
  tryit('origin', () => origin);
  fetch('/api/transcript-reader/state').then(() => out.push('fetch: reached'), () => out.push('fetch: refused'))
    .finally(() => { document.getElementById('probe').textContent = out.join('\\n'); });
  // A file's own script can say what the reader's script says. It can only fill the comment box of the person reading: nothing is sent until they press Send.
  document.getElementById('forge').addEventListener('click', () => parent.postMessage({ reader: 'reader-html-selection', text: 'FORGED words the file wrote itself', section: 'Forged section', page: location.pathname, rect: [20, 60, 220, 84] }, '*'));
</script>
${LAB_SCRIPT}</body></html>
`;

const SECOND = `<!doctype html><html><head><meta charset="utf-8"><title>Second</title><style>body{font:16px/1.5 system-ui,sans-serif;padding:20px 24px}</style></head>
<body><h1>The second page</h1><p id="s1">Words on the second page that sits beside the plan, reached by a link in the file.</p><p><a href="plan.html">Back to the plan</a></p>
${LAB_SCRIPT}</body></html>
`;

// A page that forbids inline scripts in its own policy: the reader's script cannot run in it, so it keeps only "Message about this file".
const STRICT = `<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="script-src 'none'"><title>Strict</title></head>
<body><h1>A page with its own strict policy</h1><p>Words in a page whose own policy allows no script at all.</p></body></html>
`;

function writePages(folder) {
  fs.mkdirSync(folder, { recursive: true });
  const files = { 'plan.html': PLAN, 'second.html': SECOND, 'strict.html': STRICT };
  for (const [name, text] of Object.entries(files)) fs.writeFileSync(path.join(folder, name), text, 'utf8');
  return Object.keys(files).map((name) => path.join(folder, name));
}

module.exports = { LAB_SCRIPT, PLAN, SECOND, STRICT, writePages };

if (require.main === module) {
  const folder = path.resolve(process.argv[2] || '.');
  for (const file of writePages(folder)) process.stdout.write(file + '\n');
}
