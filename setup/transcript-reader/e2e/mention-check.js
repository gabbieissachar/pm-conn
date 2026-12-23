#!/usr/bin/env node
'use strict';

// The @ list of the message box, in a real browser (chrome-devtools-axi, real key presses and clicks), against a lab copy of the reader on its own port with a
// fake Herdr and a fake `fm-session` (pane_lab.py: the registry is the lab's own file; nothing real is read, typed or sent). By hand, not part of `node --test`
// (it needs chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/mention-check.js <scratch folder> [screenshots folder]
//   MENTION_BEFORE=1 node ... mention-check.js <folder> [shots]   (a reader that has no @ list: only the pictures, and that nothing opens)
//
// It checks, with 42 registered names (LAB_REGISTERED=30): that typing @ opens the list above the box, inside the window, with the live names first and each
// row saying live or not live; that more letters narrow it and mark the match; that Down, Up, Ctrl+N and Ctrl+P move (round at both ends, the list scrolling to the
// row) while the caret stays in the box; that Enter, Tab and a click insert @name (and Enter does not send); that Esc closes and Enter with nothing matching still
// sends; that an address, a caret that leaves the word and Shift+Enter close or never open it; the list in the middle of a message; a name added to the registry
// showing up; the unavailable message; and the list at 1000 and 330 px (the lite page, a Watch column), in a short window, in light and dark, with the contrast
// of the text measured.

const fs = require('fs');
const path = require('path');
const { spawn, execFileSync } = require('child_process');
const { make, freePort, sleep } = require('./axi');

process.env.LAB_REGISTERED = process.env.LAB_REGISTERED || '30';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-mention-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const BEFORE = Boolean(process.env.MENTION_BEFORE);
const { SESSION, axi, ev, until, check, startLab, openPage, pick, finish } = make('reader-mention-check');
// A real mouse click on the element a CSS selector names. (The accessibility snapshot lists no options of an ARIA listbox, so a click by @uid cannot reach a row.)
const clickSel = (selector) => execFileSync('chrome-devtools-axi', ['run'], { input: `await page.click(${JSON.stringify(selector)});`, encoding: 'utf8', timeout: 60000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } });

// Small page-side helpers, each under the 900 characters one eval may carry.
const INSTALL = [
  `window.__rows = () => [...document.querySelectorAll('#dock-mention-list li[role=option]')]; window.__box = () => document.getElementById('dock-text');
   window.__names = () => window.__rows().map(r => r.querySelector('.mname').textContent); return true;`,
  `window.__state = () => { const p = document.getElementById('dock-mention'), b = window.__box(), rows = window.__rows(), a = rows.findIndex(r => r.getAttribute('aria-selected') === 'true');
     return { open: Boolean(p) && !p.hidden, n: rows.length, active: a, activeName: a >= 0 ? rows[a].querySelector('.mname').textContent : '', value: b.value, caret: b.selectionStart, focus: document.activeElement.id,
       desc: b.getAttribute('aria-activedescendant') || '', empty: p ? (p.querySelector('.mention-empty') || {}).textContent || '' : '' }; }; return true;`,
  `window.__geo = () => { const p = document.getElementById('dock-mention'), b = window.__box(), l = document.getElementById('dock-mention-list'), r = p.getBoundingClientRect(), t = b.getBoundingClientRect(), q = l.getBoundingClientRect(), a = window.__rows().find(x => x.getAttribute('aria-selected') === 'true');
     const ar = a && a.getBoundingClientRect(); return { top: Math.round(r.top), bottom: Math.round(r.bottom), left: Math.round(r.left), right: Math.round(r.right), boxTop: Math.round(t.top), listH: Math.round(q.height), scroll: l.scrollHeight, client: l.clientHeight,
       activeInView: !a || (ar.top >= q.top - 1 && ar.bottom <= q.bottom + 1), vw: innerWidth, vh: innerHeight, overflowX: document.documentElement.scrollWidth > innerWidth }; }; return true;`,
  `const lum = c => { const [r, g, b] = c.match(/[\\d.]+/g).slice(0, 3).map(Number).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
   window.__ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); }; return true;`,
  `window.__contrast = () => { const bg = getComputedStyle(document.getElementById('dock-mention')).backgroundColor, rows = window.__rows(), cs = e => getComputedStyle(e).color, q = (r, k) => window.__ratio(cs(r.querySelector(k)), bg);
     const live = rows.find(r => r.classList.contains('is-live')), off = rows.find(r => !r.classList.contains('is-live')), o = {};
     if (live) { o.liveName = q(live, '.mname'); o.liveTag = q(live, '.mtag'); } if (off) { o.offName = q(off, '.mname'); o.offTag = q(off, '.mtag'); }
     o.foot = window.__ratio(cs(document.getElementById('dock-mention-keys')), bg); return o; }; return true;`,
];
const install = () => INSTALL.forEach((code) => ev(code));
const state = () => ev('return window.__state();');
const geo = () => ev('return window.__geo();');
const names = () => ev('return window.__names();');
const focusBox = () => ev(`window.__box().focus(); return true;`);
const setBox = (text, caret) => ev(`const b = window.__box(); b.focus(); b.value = ${JSON.stringify(text)}; const c = ${caret === undefined ? 'b.value.length' : caret}; b.setSelectionRange(c, c); b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
const clearBox = () => ev(`const b = window.__box(); b.value = ''; b.dispatchEvent(new Event('input', { bubbles: true })); b.focus(); return true;`);
const type = async (text, wait = 450) => { axi('type', text); await sleep(wait); };
const press = async (key, wait = 250) => { axi('press', key); await sleep(wait); };
const shot = (name) => axi('screenshot', path.join(shots, name));
// emulate drops the viewport when it is given only a colour scheme, so every call carries both.
let VP = '1000x900x1';
const scheme = (name) => axi('emulate', '--viewport', VP, '--color-scheme', name);
const dark = () => scheme('dark');
const light = () => scheme('light');
const viewport = (vp) => { VP = vp; light(); };
const prompts = (lab) => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split('\n') : []).filter((l) => /^PROMPT/.test(l));
const LIVE = ['camper', 'lab-session-03', 'lab-session-06', 'lab-session-09', 'lab-session-12', 'lab-session-15', 'lab-session-18', 'lab-session-21', 'lab-session-24', 'lab-session-27', 'lab-session-30', 'corebrain-dev', 'extra-big-boss', 'teach-camper', 'teach-onboarding'];

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, port, stop } = await startLab(folder);
  const extra = [];
  try {
    await openPage(page, '1000x900x1');
    light(); await sleep(400);   // the browser's own scheme is dark: every picture says which it is
    pick('cp-calendar-search'); await sleep(900);
    check(/To cp-calendar-search/.test(ev(`return document.getElementById('dock-status').textContent;`)), 'the message box aims at the picked pane');

    if (BEFORE) {
      ev(`document.getElementById('dock-text').focus(); return true;`); await type('@ca', 700);
      check(ev(`return !document.getElementById('dock-mention');`), 'before: typing @ in the box opens no list (the page has none)');
      shot('before-01-1000-light.png');
      dark(); await sleep(400); shot('before-02-1000-dark.png'); light();
      viewport('330x800x1'); await sleep(500); ev(`document.getElementById('dock-text').focus(); return true;`); await type('@', 500); shot('before-03-330.png');
      viewport('1000x900x1');
      return finish(stop);
    }

    install();
    const known = JSON.parse(fs.readFileSync(lab.registered, 'utf8'));
    check(known.length === 42, 'the lab registry has 42 names', String(known.length));

    // ---- 1. @ opens the list above the box
    focusBox(); await type('@', 900);
    let s = state(), g = geo();
    check(s.open && s.n === 42, 'typing @ opens the list with every registered session', JSON.stringify({ open: s.open, n: s.n }));
    check(s.focus === 'dock-text' && s.value === '@', 'the caret stays in the message box', `${s.focus} "${s.value}"`);
    const first = await names();
    check(JSON.stringify(first.slice(0, 15)) === JSON.stringify(LIVE), 'the live sessions come first, by name', first.slice(0, 15).join(', '));
    check(first.slice(15).every((n, i, all) => i === 0 || all[i - 1].toLowerCase() <= n.toLowerCase()), 'then the ones not live, by name', first.slice(15, 20).join(', ') + ' ...');
    check(s.active === 0 && s.activeName === 'camper' && s.desc === 'dock-mention-o0', 'the first row is the chosen one, and the box points at it for a screen reader', `${s.active} ${s.activeName} ${s.desc}`);
    check(g.bottom <= g.boxTop && g.top >= 0 && g.left >= 0 && g.right <= g.vw && !g.overflowX, 'the list is above the box, inside the window, with no sideways scroll', JSON.stringify(g));
    check(g.scroll > g.client && g.listH <= 280, '42 rows scroll inside a list no taller than 280 px', `${g.listH} px high, ${g.scroll} of content`);
    const looks = ev(`const r = window.__rows(); return { first: r[0].querySelector('.mtag').textContent, firstLive: r[0].classList.contains('is-live'), off: r[15].querySelector('.mtag').textContent, offLive: r[15].classList.contains('is-live'), cnt: document.getElementById('dock-mention-count').textContent, role: document.getElementById('dock-mention-list').getAttribute('role') };`);
    check(looks.first === 'conn · live' && looks.firstLive && /^claude · not live$/.test(looks.off) && !looks.offLive, 'each row says what it is and whether it is live', JSON.stringify(looks));
    check(looks.cnt === '42 sessions' && looks.role === 'listbox', 'the foot counts the sessions', looks.cnt);
    shot('01-open-1000-light.png');

    // ---- 2. more letters narrow the list and mark what matched
    await type('res', 500);
    s = state();
    check(JSON.stringify(await names()) === JSON.stringify(['co-op-research', 'on-research']), '@res keeps the two names with a word that starts "res"', JSON.stringify(await names()));
    check(ev(`return window.__rows().map(r => r.querySelector('b').textContent).join();`) === 'res,res', 'the matched letters are marked');
    check(ev(`return document.getElementById('dock-mention-count').textContent;`) === '2 of 42', 'the foot says 2 of 42');
    shot('02-filtered-res-light.png');
    for (let i = 0; i < 3; i++) await press('Backspace', 150);
    await sleep(300);
    check(state().n === 42 && state().value === '@', 'Backspace back to @ lists everything again', JSON.stringify(state()));

    // ---- 3. the keys move the choice; the list scrolls to it; both ends wrap
    await press('ArrowDown'); await press('ArrowDown');
    s = state(); check(s.active === 2 && s.activeName === 'lab-session-06' && s.focus === 'dock-text' && s.value === '@', 'Down twice chooses the third row, and the box keeps the caret and its text', `${s.active} ${s.activeName} "${s.value}"`);
    shot('03-keys-down-light.png');
    await press('ArrowUp'); check(state().active === 1, 'Up goes back one');
    await press('Control+n'); await press('Control+n'); check(state().active === 3, 'Ctrl+N goes down');
    await press('Control+p'); check(state().active === 2, 'Ctrl+P goes up');
    await press('ArrowUp'); await press('ArrowUp'); await press('ArrowUp');
    s = state(); g = geo();
    check(s.active === 41 && g.activeInView, 'Up from the first row goes round to the last, and the list scrolls to it', `${s.active} ${s.activeName} in view ${g.activeInView}`);
    shot('04-wrapped-to-last-light.png');
    await press('ArrowDown'); s = state(); g = geo();
    check(s.active === 0 && g.activeInView, 'Down from the last row goes round to the first, and the list scrolls back', `${s.active} in view ${g.activeInView}`);
    for (let i = 0; i < 20; i++) axi('press', 'ArrowDown');
    await sleep(300); s = state(); g = geo();
    check(s.active === 20 && g.activeInView, 'twenty Downs stay in view all the way', `${s.active} ${s.activeName}`);

    // ---- 4. Enter inserts, and does not send
    await setBox('', 0); await type('@cam', 600);
    check(JSON.stringify(await names()) === JSON.stringify(['camper', 'teach-camper']), '@cam lists camper first (it starts with cam), then teach-camper (a word that starts with cam)');
    const weights = ev(`const r = window.__rows()[0], n = getComputedStyle(r.querySelector('.mname')), b = getComputedStyle(r.querySelector('b')); return { name: Number(n.fontWeight), hit: Number(b.fontWeight), size: n.fontSize, live: r.classList.contains('is-live') };`);
    check(weights.live && weights.name <= 500 && weights.hit >= 700 && weights.size === '14px', 'in a live row too only the matched letters are bold (the page\'s own .live badge style does not leak in)', JSON.stringify(weights));
    await press('Enter', 400); s = state();
    check(s.value === '@camper ' && s.caret === 8 && !s.open && s.focus === 'dock-text', 'Enter puts @camper and a space in the box, with the caret after it, and closes the list', JSON.stringify({ v: s.value, c: s.caret, open: s.open }));
    check(prompts(lab).length === 0, 'and Enter did not send the message', `${prompts(lab).length} sent`);
    shot('05-picked-light.png');
    await type('what do you think?', 300);
    check(state().value === '@camper what do you think?' && !state().open, 'typing on carries the message on, the list stays shut');

    // ---- 5. Tab inserts; a click inserts; the pick inside a message keeps the words around it
    await setBox('', 0); await type('@meta', 500); await press('Tab', 400); s = state();
    check(s.value === '@corebrain-dev ' && s.focus === 'dock-text', 'Tab inserts too, and the focus stays in the box', JSON.stringify({ v: s.value, f: s.focus }));
    await setBox('ask  about the plan', 4); await type('@te', 600);
    check(state().open && (await names()).join() === 'teach-camper,teach-onboarding', 'in the middle of a message the list opens at the caret');
    shot('06-mid-text-light.png');
    clickSel('#dock-mention-o1'); await sleep(500); s = state();
    check(s.value === 'ask @teach-onboarding about the plan', 'a click on a row inserts it in place, keeping the words after the caret', JSON.stringify(s.value));
    check(!s.open && s.focus === 'dock-text', 'the click closed the list and left the focus in the box', JSON.stringify({ open: s.open, f: s.focus }));

    // ---- 6. Esc, and a word that matches nothing
    await setBox('', 0); await type('@on', 500); check(state().open, '@on opens the list');
    await press('Escape', 300); s = state();
    check(!s.open && s.value === '@on' && s.focus === 'dock-text', 'Esc closes the list and leaves the words', JSON.stringify({ open: s.open, v: s.value }));
    await press('ArrowLeft', 300); await press('ArrowRight', 300);
    check(!state().open, 'moving the caret along the same word does not open it again');
    await type('l', 500); check(state().open, 'another letter does');
    await type('zzz', 500); s = state();
    check(s.open && s.n === 0 && /No registered session matches @onlzzz\./.test(s.empty), 'a word that matches nothing says so', s.empty);
    shot('07-no-match-light.png');
    await press('Enter', 400);
    check(ev(`return /^Undo/.test(document.getElementById('dock-send').textContent) && document.getElementById('dock-text').readOnly;`), 'Enter with nothing to pick sends the message (it is in its Undo window)', ev(`return document.getElementById('dock-send').textContent;`));
    await press('Escape', 400);
    check(ev(`return document.getElementById('dock-text').value;`) === '@onlzzz' && !ev(`return document.getElementById('dock-text').readOnly;`), 'Esc takes it back: the words are in the box again, unlocked');

    // ---- 7. where it must stay shut, and where it shuts
    await setBox('write to jordan@acmecorp.example', undefined); await sleep(400);
    check(!state().open, 'an address (name@host) does not open the list');
    await setBox('ask @cam', undefined); await sleep(500); check(state().open, 'ask @cam opens it');
    await press('Home', 400); check(!state().open, 'moving the caret out of the word closes it');
    await press('End', 500); check(state().open, 'and back into it opens it again');
    await press('Shift+Enter', 400); s = state();
    check(!s.open && s.value === 'ask @cam\n' && prompts(lab).length === 0, 'Shift+Enter starts a new line and closes the list (it is not a pick, and nothing is sent)', JSON.stringify(s.value));
    await setBox('ask @cam', undefined); await sleep(500);
    ev(`window.__box().blur(); return true;`); await sleep(300);
    check(!state().open, 'leaving the box closes the list');
    await clearBox(); await sleep(300);

    // ---- 8. a name added to the registry shows up (the server keeps a reading 10 s, the page 4 s; a look at an old list is answered at once and the new reading joins it, with no key pressed)
    known.push({ name: 'zeta-newcomer', harness: 'claude', pid: 49999, live: true, pending: 0, cwd: '/lab/zeta', name_source: 'explicit', wake: 'none' });
    fs.writeFileSync(lab.registered, JSON.stringify(known));
    await sleep(11000);
    await type('@zeta', 300);
    for (let i = 0; i < 20 && (await names()).join() !== 'zeta-newcomer'; i++) await sleep(400);
    check((await names()).join() === 'zeta-newcomer', 'a session registered meanwhile is listed once the readings are renewed', (await names()).join());
    await clearBox();

    // ---- 9. dark, and the contrast of what is drawn
    ev(`return true;`); light(); await sleep(300);
    await type('@', 700);
    let c = ev('return window.__contrast();');
    const floor = 4.5;
    check(Object.values(c).every((v) => v >= floor), 'light: every text of the list has a contrast of at least 4.5:1', JSON.stringify(Object.fromEntries(Object.entries(c).map(([k, v]) => [k, +v.toFixed(2)]))));
    dark(); await sleep(500);
    c = ev('return window.__contrast();');
    check(Object.values(c).every((v) => v >= floor), 'dark: the same', JSON.stringify(Object.fromEntries(Object.entries(c).map(([k, v]) => [k, +v.toFixed(2)]))));
    shot('08-open-1000-dark.png');
    await type('res', 500); shot('09-filtered-res-dark.png');
    await press('ArrowDown', 300); shot('10-second-row-dark.png');
    light(); await sleep(300); await clearBox();

    // ---- 10. a short window: the list stops below the top of the window
    viewport('1000x420x1'); await sleep(600);
    focusBox(); await type('@', 800); g = geo();
    check(g.top >= 0 && g.bottom <= g.boxTop && g.listH >= 64, 'in a 420 px high window the list is cut to fit below the top edge', JSON.stringify(g));
    shot('11-short-window-light.png');
    await clearBox(); viewport('1000x900x1'); await sleep(400);

    // ---- 11. the lite page (a Watch column), 330 px wide
    const lite = `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.search}`;
    axi('open', 'about:blank'); viewport('330x800x1'); axi('open', lite); await sleep(2500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    await until(`return { ok: document.getElementById('dock') && !document.getElementById('dock').hidden };`, 'the lite page message box', 30000);
    install(); focusBox(); await type('@', 1000); s = state(); g = geo();
    check(s.open && s.n === 43, 'the lite page opens the list too', JSON.stringify({ open: s.open, n: s.n }));
    check(g.left >= 0 && g.right <= g.vw && g.top >= 0 && g.bottom <= g.boxTop && !g.overflowX, 'at 330 px it stays inside the column, with no sideways scroll', JSON.stringify(g));
    const foot = ev(`const f = document.querySelector('.mention-foot'), k = document.getElementById('dock-mention-keys'); return { fits: f.scrollWidth <= f.clientWidth + 1, keysCut: k.scrollWidth > k.clientWidth, text: k.textContent };`);
    check(foot.fits, 'the foot fits the 330 px column (the key hint is cut with … rather than wrapping)', JSON.stringify(foot));
    shot('12-lite-330-light.png');
    await type('cam', 500); await press('ArrowDown', 300); shot('13-lite-330-filtered-light.png');
    dark(); await sleep(500); shot('14-lite-330-dark.png'); light(); await sleep(300);
    await press('Enter', 400);
    check(/^@teach-camper /.test(state().value), 'Enter picks the chosen row there too (the second row after one Down)', state().value);
    await clearBox();

    // ---- 12. nothing registered, and the tool missing: the list says so, and the page keeps working
    fs.writeFileSync(lab.registered, '[]');
    const second = await freePort();
    const out2 = fs.openSync(path.join(folder, 'server2.log'), 'a');
    const server2 = spawn('node', [path.join(lab.repo, 'setup', 'transcript-reader', 'server.js'), '--port', String(second), '--root', lab.repo], {
      stdio: ['ignore', out2, out2], env: { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH, FM_SESSION_BIN: path.join(folder, 'no-such-tool', 'fm-session') },
    });
    extra.push(server2);
    for (let i = 0; i < 50; i++) { try { const r = await fetch(`http://localhost:${second}/setup/transcript-reader/out/prototype.html`); if (r.ok) break; } catch (e) { /* not up yet */ } await sleep(200); }
    VP = '1000x900x1';
    await openPage(`http://localhost:${second}/setup/transcript-reader/out/prototype.html`, '1000x900x1');
    light(); await sleep(400);
    pick('cp-calendar-search'); await sleep(900);
    install(); focusBox(); await type('@', 1200); s = state();
    check(s.open && s.n === 0 && /not installed here/.test(s.empty), 'with the tool missing the list says the sessions cannot be listed, and why', s.empty);
    shot('15-tool-missing-light.png');
    await type('hello', 300);
    check(state().value === '@hello' && !prompts(lab).length, 'and the box still works as a box');
    await clearBox(); await sleep(200);
  } catch (error) {
    check(false, 'the run finished', error.message);
    try { process.stdout.write(axi('snapshot').split('\n').filter((l) => /listbox|dock/.test(l)).slice(0, 12).join('\n') + '\n'); } catch (e) { /* no page */ }
    try { shot('99-stuck.png'); } catch (e) { /* no page */ }
  }
  for (const child of extra) { try { child.kill(); } catch (e) { /* gone */ } }
  finish(stop);
})();
