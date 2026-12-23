#!/usr/bin/env node
'use strict';

// "Copy path" in the Documents view, in a real browser (chrome-devtools-axi, real clicks, the browser's own clipboard), against a lab copy of the reader on its own
// port with a fake Herdr (never a real pane, never the owner's server). By hand, not part of `node --test` (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/doc-copy-path-check.js <scratch folder> [screenshots folder]
//   DOC_COPY_BEFORE=1 node ... doc-copy-path-check.js <folder> [shots]   (a reader that has no such button: only the pictures, and what the header holds)
//
// The lab (pane_lab.py, LAB_DOCS=2) has two markdown files and an HTML page that crew-1's latest reply names; the check adds a picture the same way. It checks, for
// each kind of file: that the header has a "Copy path" button beside the file's other buttons, that one real click hands the file's full path (and nothing else) to the
// browser's clipboard and says "Copied" for a moment, and that the words come back; that the older way of copying (a page on a plain http address has no clipboard
// API) hands over the same path; that a refused clipboard says "Copy failed"; and the button in the expanded view's header, at 390 px (a phone: touch size, no
// sideways scroll), in a narrow window, in light and in dark (contrast of the button in each state).
// The clipboard itself cannot be read back here (the headless browser has no read permission and its clipboard is not the system's), so the page's calls to the
// clipboard are recorded as they are made, by a wrapper that calls the browser's own function through: what the page hands over, and that the browser accepted it.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

process.env.LAB_DOCS = process.env.LAB_DOCS || '2';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-doc-copy-path-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const BEFORE = Boolean(process.env.DOC_COPY_BEFORE);
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish, sleep } = make('reader-doc-copy-path-check');

const run = (script) => execFileSync('chrome-devtools-axi', ['run'], { input: script, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });
const clickSel = (selector) => run(`await page.click(${JSON.stringify(selector)});`);
const shot = (name) => axi('screenshot', path.join(shots, name));
let VP = '1000x900x1';
const scheme = (name) => axi('emulate', '--viewport', VP, '--color-scheme', name);
const viewport = (vp, name = 'light') => { VP = vp; scheme(name); };

// The header's buttons as the page has them now (the controls row, or the expanded view's own header).
const HEADER = `window.__head = () => { const root = document.querySelector('.dlg-head') || document.getElementById('controls');
  return [...root.querySelectorAll('button.btn, a.btn')].filter(b => b.offsetParent !== null).map(b => ({ text: b.textContent.trim(), title: b.title, h: Math.round(b.getBoundingClientRect().height), w: Math.round(b.getBoundingClientRect().width), copy: b.classList.contains('copy-path'), phase: b.dataset.phase || '' })); };
  window.__copyBtn = () => document.querySelector('.copy-path'); return true;`;
const ready = () => { if (!ev('return typeof window.__head === "function" && typeof window.__contrast === "function" && Array.isArray(window.__w) && Array.isArray(window.__tl);')) { ev(HEADER); ev(LUM); ev(SPY); ev(OBS); } };   // a rebuilt page forgets them
const heads = () => { ready(); return ev('return window.__head();'); };
const copyBtn = () => { ready(); return ev(`const b = window.__copyBtn(); return b ? { text: b.textContent, title: b.title, phase: b.dataset.phase || '', h: Math.round(b.getBoundingClientRect().height), live: (document.getElementById('copy-live') || {}).textContent || null } : null;`); };
const contrast = (phase) => { ready(); return ev(`return window.__contrast(${JSON.stringify(phase || '')});`); };
const geo = () => ev(`return { vw: innerWidth, over: document.documentElement.scrollWidth > innerWidth, vh: innerHeight };`);
const openFile = (name) => ev(`const row = [...document.querySelectorAll('.frow')].find(n => n.textContent.includes(${JSON.stringify(name)})); if (!row) return false; row.click(); return true;`);
// The contrast of the button's words, as it is at rest or (phase given) as it is while it says Copied or Copy failed: the phase is set for the one reading, so the
// check does not depend on how long the browser tool takes to ask.
const LUM = `const lum = c => { const [r, g, b] = c.match(/[\\d.]+/g).slice(0, 3).map(Number).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
  window.__ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
  window.__contrast = (phase) => { const b = window.__copyBtn(); if (!b) return null; if (phase) b.dataset.phase = phase; const s = getComputedStyle(b); const o = { ratio: window.__ratio(s.color, s.backgroundColor), color: s.color, background: s.backgroundColor }; if (phase) delete b.dataset.phase; return o; }; return true;`;
// What the two buttons said and when, whatever the browser tool's own delays: every change of the words or the phase of the text button and of the icon.
const OBS = `window.__tl = []; const rec = () => { const b = document.querySelector('.copy-path'), q = document.getElementById('copypath-quick');
  const s = { t: Math.round(performance.now()), btn: b ? [b.textContent, b.dataset.phase || ''] : null, quick: q && q.offsetParent ? [q.title, q.dataset.phase || '', getComputedStyle(q.querySelector('.ic-ok')).display] : null };
  const l = window.__tl[window.__tl.length - 1]; if (!l || JSON.stringify([l.btn, l.quick]) !== JSON.stringify([s.btn, s.quick])) window.__tl.push(s); };
  new MutationObserver(rec).observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['data-phase', 'title', 'hidden', 'class'] }); rec(); return true;`;
const timeline = () => { ready(); return ev('return window.__tl;'); };
// After a click: the first change at or after index `from` that says `phase` (on the text button, or with quick the icon), then the one that takes it back.
async function said(from, phase, quick = false, ms = 6000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const tl = timeline(), i = tl.findIndex((e, k) => k >= from && (quick ? e.quick && e.quick[1] === phase : e.btn && e.btn[1] === phase));
    if (i >= 0) {
      const back = tl.findIndex((e, k) => k > i && (quick ? !e.quick || e.quick[1] === '' : !e.btn || e.btn[1] === ''));
      if (back >= 0) return { said: tl[i], back: tl[back], held: tl[back].t - tl[i].t, tl };
    }
    await sleep(200);
  }
  return null;
}
const HELD = (r) => r && r.held >= 1200 && r.held <= 2600;

// The page's calls to the clipboard, recorded and passed through: the API (and whether the browser took it) and the old way (a textarea selected, then `copy`).
const SPY = `window.__w = []; const c = navigator.clipboard, o = c.writeText.bind(c);
  c.writeText = t => { const rec = { via: 'api', text: t, ok: null }; window.__w.push(rec); return o(t).then(v => { rec.ok = true; return v; }, e => { rec.ok = false; throw e; }); };
  const e = document.execCommand.bind(document);
  document.execCommand = (cmd, ...r) => { const t = [...document.body.children].filter(n => n.tagName === 'TEXTAREA').pop(); const ok = e(cmd, ...r); window.__w.push({ via: 'exec', cmd, text: t ? t.value : null, ok }); return ok; }; return true;`;
const writes = () => { ready(); return ev('return window.__w;'); };
const lastWrite = () => { const w = writes(); return w[w.length - 1] || null; };

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, stop } = await startLab(folder);
  let g;
  const docs = path.join(lab.home, 'lab-docs');
  const files = { md: path.join(docs, 'notes-1.md'), md2: path.join(docs, 'notes-2.md'), html: path.join(docs, 'sketch.html'), image: path.join(docs, 'screen.png') };
  try {
    // A picture, named by a new reply of crew-1 (a 1x1 PNG: the view fits it to the width).
    fs.writeFileSync(files.image, Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64'));
    const log = path.join(lab.home, '.claude', 'projects', '-lab-crew-1', lab.crew[0] + '.jsonl');
    const at = new Date().toISOString();
    fs.appendFileSync(log, [
      { type: 'user', uuid: 'u-pic', timestamp: at, cwd: '/lab/crew-1', message: { role: 'user', content: 'And a picture?' } },
      { type: 'assistant', timestamp: at, cwd: '/lab/crew-1', message: { role: 'assistant', content: [{ type: 'text', text: `The screen is ${files.image}, and the notes are ${files.md} and ${files.md2}, the page ${files.html}.` }] } },
    ].map((r) => JSON.stringify(r) + '\n').join(''));
    await sleep(7000);   // a build, and the page's own poll takes it

    await openPage(page, '1000x900x1');
    pick('crew-1'); await sleep(900);
    ev(`document.getElementById('view-doc').click(); return true;`); await sleep(900);
    await until(`return { ok: [...document.querySelectorAll('.frow')].some(n => n.textContent.includes('screen.png')) };`, 'the picture in the file list', 40000);
    ev(HEADER); ev(LUM); ev(SPY); ev(OBS);
    scheme('light'); await sleep(400);

    // ---- 1. a markdown file: the header and what the button does
    check(openFile('notes-1.md'), 'the Documents view lists notes-1.md and opens it'); await sleep(800);
    let hs = heads();
    process.stdout.write(`      header buttons: ${hs.map((b) => b.text).join(' | ')}\n`);
    if (BEFORE) {
      check(!hs.some((b) => /copy path/i.test(b.text)) && !hs.some((b) => b.copy), 'before: the header of an open document has no way to copy its path', hs.map((b) => b.text).join(' | '));
      const summary = ev(`const s = document.querySelector('#controls .summary'); return s ? { text: s.textContent, title: s.title } : null;`);
      process.stdout.write(`      the summary line says "${summary && summary.text}" and its tooltip holds the full path: ${summary && summary.title}\n`);
      shot('before-01-markdown-1000-light.png');
      openFile('sketch.html'); await sleep(900); shot('before-02-html-1000-light.png');
      viewport('1000x900x1', 'dark'); await sleep(400); shot('before-03-html-1000-dark.png');
      viewport('390x844x2,mobile,touch', 'light'); await sleep(900); shot('before-04-html-390.png');
      return finish(stop);
    }
    const mdHead = hs.find((b) => b.copy);
    check(mdHead && mdHead.text === 'Copy path', 'the header has a "Copy path" button', JSON.stringify(mdHead));
    check(mdHead && mdHead.title.includes(files.md), 'its tooltip names the file it copies', mdHead && mdHead.title);
    const names = hs.map((b) => b.text);
    check(names.indexOf('Copy path') > names.indexOf('Message about this file'), 'it sits with the file\'s other buttons, after Message about this file', names.join(' | '));
    shot('01-markdown-1000-light.png');
    let from = timeline().length;
    clickSel('.copy-path');
    let r = await said(from, 'copied');
    check(r && r.said.btn[0] === 'Copied', 'a click says Copied', JSON.stringify(r && r.said));
    check(HELD(r), 'for about a second and a half, and then the words come back', r && `${r.held} ms, then ${JSON.stringify(r.back.btn)}`);
    const w1 = writes();
    check(w1.length === 1 && w1[0].via === 'api' && w1[0].text === files.md && w1[0].ok === true, 'one click hands the full path of the open file, and nothing else, to the clipboard, and the browser took it', JSON.stringify(w1));
    check(/copied/i.test(copyBtn().live || ''), 'and says it to a screen reader too', copyBtn().live);
    // the picture of the moment: held on the page for a second look (a copy again, the look taken straight away)
    clickSel('.copy-path'); await sleep(120); shot('02-markdown-copied-1000-light.png');
    await said(timeline().length - 1, '', false, 4000); await sleep(1800);

    // ---- 2. another file: the path of that one
    openFile('notes-2.md'); await sleep(800);
    clickSel('.copy-path'); await sleep(300);
    check(lastWrite().text === files.md2 && lastWrite().ok === true, 'another markdown file copies its own path', JSON.stringify(lastWrite()));
    await sleep(1900);
    const before2 = writes().length;
    clickSel('.copy-path'); clickSel('.copy-path'); await sleep(2800);
    check(copyBtn().text === 'Copy path' && writes().length === before2 + 2, 'two quick clicks copy twice and end with the words back', JSON.stringify([copyBtn().text, writes().length - before2]));

    // ---- 3. an HTML page and a picture
    openFile('sketch.html'); await sleep(1200);
    hs = heads();
    check(hs.some((x) => x.copy), 'an HTML page has the button too', hs.map((x) => x.text).join(' | '));
    clickSel('.copy-path'); await sleep(300);
    check(lastWrite().text === files.html, 'and copies the page\'s path', JSON.stringify(lastWrite()));
    shot('03-html-1000-light.png');
    await sleep(1900);
    check(openFile('screen.png'), 'the picture is listed'); await sleep(1200);
    hs = heads();
    check(hs.some((x) => x.copy), 'a picture has the button too', hs.map((x) => x.text).join(' | '));
    clickSel('.copy-path'); await sleep(300);
    check(lastWrite().text === files.image, 'and copies the picture\'s path', JSON.stringify(lastWrite()));
    await sleep(1900);

    // ---- 4a. a page on a plain http address has no clipboard API: the old way (a textarea selected, then copy) hands over the same path
    openFile('notes-1.md'); await sleep(800);
    ev(`Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true }); const h = document.querySelector('.doc-body h1'); getSelection().selectAllChildren(h); window.__sel = getSelection().toString(); return true;`);
    from = timeline().length;
    ev(`document.querySelector('.copy-path').focus(); return true;`);
    axi('press', 'Enter');   // a keyboard user: the focus is on the button
    r = await said(from, 'copied');
    const kept = ev(`return { focus: document.activeElement && document.activeElement.className, selected: getSelection().toString(), before: window.__sel };`);
    check(/copy-path/.test(kept.focus) && kept.selected === kept.before && kept.before !== '', 'the older way, from the keyboard, leaves the focus on the button and the selected words selected', JSON.stringify(kept));
    const old = lastWrite();
    check(r && old && old.via === 'exec' && old.cmd === 'copy' && old.text === files.md && old.ok === true, 'with no clipboard API the older way copies the same path and says Copied', JSON.stringify([old, r && r.said.btn]));
    ev(`delete navigator.clipboard; return true;`);
    await sleep(500);

    // ---- 4. a clipboard that refuses
    ev(`window.__kw = navigator.clipboard.writeText; window.__ke = document.execCommand; navigator.clipboard.writeText = () => Promise.reject(new Error('refused')); document.execCommand = () => false; return true;`);
    from = timeline().length;
    clickSel('.copy-path');
    r = await said(from, 'failed');
    check(r && r.said.btn[0] === 'Copy failed', 'a clipboard that refuses says Copy failed, and the words come back', JSON.stringify(r && [r.said.btn, r.back.btn]));
    check(HELD(r), 'after the same moment', r && `${r.held} ms`);
    clickSel('.copy-path'); await sleep(150); shot('04-failed-1000-light.png');
    ev(`navigator.clipboard.writeText = window.__kw; document.execCommand = window.__ke; return true;`);
    await sleep(2000);

    // ---- 5. the expanded view
    const expand = ev(`const e = [...document.querySelectorAll('#controls .btn')].find(x => x.textContent === 'Expand'); if (!e) return false; e.click(); return true;`);
    check(expand, 'the Documents view has Expand'); await sleep(900);
    hs = heads();
    check(hs.some((x) => x.copy), 'the expanded view\'s own header has the button', hs.map((x) => x.text).join(' | '));
    clickSel('.dlg-head .copy-path'); await sleep(300);
    check(lastWrite().text === files.md && lastWrite().ok === true, 'and it copies the open file\'s path', JSON.stringify(lastWrite()));
    shot('05-expanded-1000-light.png');
    await sleep(1900);
    viewport('500x800x1', 'light'); await sleep(700);
    hs = heads();
    g = geo();
    check(hs.some((x) => x.copy) && !g.over, 'at 500 px the expanded header still has it, with no sideways scroll', JSON.stringify({ over: g.over, buttons: hs.map((x) => x.text) }));
    shot('06-expanded-500-light.png');
    ev(`document.querySelector('.dlg-close').click(); return true;`); await sleep(500);
    viewport('1000x900x1', 'light'); await sleep(500);

    // ---- 6. light and dark: the words of the button, at rest and while it says Copied or Copy failed
    for (const scheme_ of ['light', 'dark']) {
      viewport('1000x900x1', scheme_); await sleep(600);
      for (const phase of ['', 'copied', 'failed']) {
        const c = contrast(phase);
        check(c && c.ratio >= 4.5, `${scheme_}: the button's words read against its background${phase ? ` while it says ${phase === 'copied' ? 'Copied' : 'Copy failed'}` : ''} (WCAG AA)`, JSON.stringify(c));
      }
      if (scheme_ === 'dark') { from = timeline().length; clickSel('.copy-path'); await sleep(150); shot('07-copied-1000-dark.png'); await said(from, 'copied'); }
    }
    await sleep(1800);
    viewport('1000x900x1', 'light'); await sleep(500);

    // ---- 7. a phone: the header is folded to one line, and the icon is the way to copy; unfolded, the text button is
    viewport('390x844x2,mobile,touch', 'light'); await sleep(1000);
    const QUICK = `const q = document.getElementById('copypath-quick'); if (!q || q.offsetParent === null) return null; const r = q.getBoundingClientRect(); return { w: Math.round(r.width), h: Math.round(r.height), phase: q.dataset.phase || '', label: q.getAttribute('aria-label'), title: q.title, tick: getComputedStyle(q.querySelector('.ic-ok')).display, mark: getComputedStyle(q.querySelector('.ic-copy')).display, path: q.dataset.copyPath };`;
    const quick = () => { ready(); return ev(QUICK); };
    const folded = ev(`return document.getElementById('bar').classList.contains('collapsed');`);
    g = geo();
    let q = quick();
    check(folded && q && !g.over, 'at 390 px the header is folded and has the Copy path icon, with no sideways scroll', JSON.stringify({ folded, q: q && { w: q.w, h: q.h }, over: g.over }));
    check(q && q.w >= 44 && q.h >= 44, 'the icon is a touch-sized target (44 px)', JSON.stringify(q && { w: q.w, h: q.h }));
    check(q && q.label === 'Copy path' && q.path === files.md && q.tick === 'none' && q.title.endsWith(files.md), 'it is named Copy path, carries the open file\'s path, names it in its tooltip and shows the copy mark', JSON.stringify(q));
    shot('08-phone-390-light-folded.png');
    from = timeline().length;
    clickSel('#copypath-quick');
    r = await said(from, 'copied', true);
    check(r && r.said.quick[0] === 'Copied' && r.said.quick[2] !== 'none' && lastWrite().text === files.md && lastWrite().ok === true, 'a tap copies the path, and the icon shows a tick and its tooltip says Copied', JSON.stringify([r && r.said.quick, lastWrite()]));
    check(HELD(r) && r.back.quick && r.back.quick[0].startsWith('Copy the full path') && r.back.quick[2] === 'none', 'and the mark comes back after the same moment', r && `${r.held} ms, then ${JSON.stringify(r.back.quick)}`);
    clickSel('#copypath-quick'); await sleep(150); shot('09-phone-copied-390-light.png');
    await sleep(2000);
    ev(`window.__kw = navigator.clipboard.writeText; window.__ke = document.execCommand; navigator.clipboard.writeText = () => Promise.reject(new Error('refused')); document.execCommand = () => false; return true;`);
    from = timeline().length;
    clickSel('#copypath-quick');
    r = await said(from, 'failed', true);
    check(r && r.said.quick[0] === 'Copy failed' && r.said.quick[2] === 'none', 'a refused clipboard shows a cross and says Copy failed', JSON.stringify(r && r.said.quick));
    clickSel('#copypath-quick'); await sleep(150); shot('10-phone-failed-390-light.png');
    ev(`navigator.clipboard.writeText = window.__kw; document.execCommand = window.__ke; return true;`);
    await sleep(2000);
    // unfolded: the text button
    ev(`document.getElementById('bar-toggle').click(); return true;`); await sleep(700);
    hs = heads(); g = geo();
    const phoneBtn = hs.find((x) => x.copy);
    check(phoneBtn && !g.over, 'unfolded, the header has the Copy path button, with no sideways scroll', JSON.stringify({ over: g.over, buttons: hs.map((x) => x.text) }));
    check(phoneBtn && phoneBtn.h >= 44, 'and it is a touch-sized target (44 px high)', JSON.stringify(phoneBtn));
    check(quick() === null, 'and the icon is not drawn too (the header shows one or the other)');
    shot('11-phone-390-light-unfolded.png');
    from = timeline().length;
    clickSel('.copy-path');
    r = await said(from, 'copied');
    check(r && r.said.btn[0] === 'Copied' && lastWrite().text === files.md, 'a tap on the button copies and says Copied', JSON.stringify([r && r.said.btn, lastWrite()]));
    clickSel('.copy-path'); await sleep(150); shot('12-phone-button-copied-390-light.png');
    await sleep(2000);
    ev(`document.getElementById('bar-toggle').click(); return true;`); await sleep(500);
    viewport('390x844x2,mobile,touch', 'dark'); await sleep(800);
    shot('13-phone-390-dark-folded.png');
    clickSel('#copypath-quick'); await sleep(150);
    shot('14-phone-copied-390-dark.png');
    await sleep(2000);

    // ---- 8. a wide window: the open header has the button and no icon; folded, the icon
    viewport('1000x900x1', 'light'); await sleep(700);
    ev(`if (document.getElementById('bar').classList.contains('collapsed')) document.getElementById('bar-toggle').click(); return true;`); await sleep(600);
    check(quick() === null && heads().some((x) => x.copy), 'a wide window with the header open has the button and no icon');
    ev(`document.getElementById('bar-toggle').click(); return true;`); await sleep(600);
    q = quick();
    check(q && q.path === files.md, 'folded, a wide window has the icon', JSON.stringify(q));
    shot('15-wide-folded-1000-light.png');
    ev(`document.getElementById('bar-toggle').click(); return true;`); await sleep(500);
  } finally { /* finish stops the lab */ }
  finish(stop);

})().catch((error) => { process.stdout.write(`ERROR ${error.stack || error}\n`); try { axi('stop'); } catch (e) { /* not running */ } process.exit(2); });
