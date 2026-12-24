#!/usr/bin/env node
'use strict';

// The dictation script on the reader's own message box, in a real browser (chrome-devtools-axi, headless) against a lab copy of the reader on a free port with a fake Herdr
// (nothing is typed into a real pane; the owner's reader is not touched). By hand, not part of any suite (it needs chrome-devtools-axi and a Chrome):
//
//   node tools/dictation-browser-check.js <new scratch folder> [screenshots folder]
//
// The in-app check (`CONN_UI_CHECK_ONLY=dictation`) drives the script on the fixture's invented page, whose box is an `<input>`. This one draws it on the real page's `<textarea>`, in the
// reader's own CSS, light and dark, at a Watch column's width and at the Reader's: where the mic and the chip sit, whether the mirror that dims the live words lines up with the box
// (same wrapping, same height, same first-line offset), what the script says to Conn, and that nothing is sent. Conn is replaced by a stand-in handler that records the messages.
// It reads the reader's helper `e2e/axi.js` and changes nothing under `setup/`. Every `emulate` here names the size and the colour scheme together: one that names only the scheme puts the window back to its
// own size, so the screenshots would not be at the width they are named for.

const fs = require('fs');
const path = require('path');
const { make } = require('../setup/transcript-reader/e2e/axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'conn-dictation-browser-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const { axi, ev, until, check, startLab, finish, sleep } = make('conn-dictation-check');
const script = fs.readFileSync(path.join(__dirname, '..', 'Resources', 'dictation', 'page.js'), 'utf8');

// chrome-devtools-axi drops an argument of about 900 characters: a script goes in as pieces and is evaluated in the page.
const inject = (text) => {
  ev(`window.__conn = ''; return true;`);
  for (let i = 0; i < text.length; i += 600) ev(`window.__conn += ${JSON.stringify(text.slice(i, i + 600))}; return window.__conn.length;`);
  return ev(`(0, eval)(window.__conn); return true;`);
};
// A stand-in for Conn's message handler, and a record of the page's own fetches.
const BRIDGE = `window.__msgs = []; window.webkit = { messageHandlers: { connDictation: { postMessage: (m) => window.__msgs.push(JSON.parse(JSON.stringify(m))) } } };
window.__fetches = []; const of = window.fetch; window.fetch = function (u, o) { window.__fetches.push({ u: String(u), t: !!(o && o.headers && o.headers['x-transcript-reader-token']) }); return of.apply(this, arguments); }; return true;`;
const event = (e) => ev(`window.__connDictation.event(${JSON.stringify(e)}); return true;`);
const msgs = () => ev(`return window.__msgs.map(m => m.type);`);
const LONG = 'Ask leader-demo to rebase onto main and rerun the tests, then tell big-boss what changed in fm-send and why the ./run.sh --fixture step needs two more tries before it passes';

let stopLab = () => {};
(async () => {
  // The lab reader must publish no key file for Conn (server.js writes one at start unless this is 0); this check needs none.
  const { lab, port, stop } = await startLab(folder, { CONN_READER_CONN_ROUTE: '0' });
  stopLab = stop;
  fs.mkdirSync(shots, { recursive: true });
  const sid = lab.crew[0];
  const live = `http://localhost:${port}/setup/transcript-reader/out/live/index.html`;
  const open = (u) => { try { axi('open', u); } catch (e) { /* loading */ } };
  const drawn = async () => { for (let i = 0; i < 120; i += 1) { await sleep(1000); try { if (ev(`return / · Reader$/.test(document.title) && document.getElementById('main') && document.getElementById('main').children.length > 0;`)) return true; } catch (e) { /* not yet */ } } return false; };
  const logged = () => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split(/\n(?=(?:KEYS|PROMPT|TEXT) )/).filter((l) => /^(PROMPT|TEXT) /.test(l)).length : 0);
  const sentBefore = logged();

  for (const [name, viewport] of [['column', '480x900x1'], ['reader', '1000x900x1']]) {
    axi('open', 'about:blank'); axi('emulate', '--viewport', viewport, '--color-scheme', 'light');
    const url = `${live}?conn=1&watch=${name === 'column' ? 1 : 0}#s=${sid}`;
    open(url); await drawn();
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    open('about:blank'); open(url);
    check(await drawn(), `${name}: the lite page of a lab conversation is open at ${viewport.split('x')[0]} px`);
    await sleep(1500);
    ev(BRIDGE);
    inject(script);
    await sleep(500);
    // Hello first; then the registered session names (read in the background, so not before the page answers).
    check((await msgs())[0] === 'hello' && (await msgs()).every((t) => t === 'hello' || t === 'names' || t === 'target') && (await msgs()).includes('target'), `${name}: the script says hello to Conn, says it has a box to go into, and on load only reads the session names`, JSON.stringify(await msgs()));
    event({ e: 'config', lang: 'en', chord: '\u2318\u21e7Space', synthetic: false });
    // A press forged by the page's own script is ignored: an event made by script is not trusted.
    ev(`const m = document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: 9, bubbles: true })); m.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true })); document.getElementById('conn-dict-lang').click(); return true;`);
    check((await msgs()).every((t) => t === 'hello' || t === 'names' || t === 'target'), `${name}: events the page's own script makes (a forged press, a forged chip click) say nothing to Conn`, JSON.stringify(await msgs()));
    // From here the stand-in plays Conn's check, whose events are made by script.
    event({ e: 'config', lang: 'en', chord: '\u2318\u21e7Space', synthetic: true });
    const row = ev(`const r = document.querySelector('.dock-row'); return [...r.children].filter(e => e.id).map(e => e.id);`);
    check(row.join(',').includes('dock-photo,dock-text,conn-dict,dock-add'), `${name}: the mic and the chip sit between the box and Add`, row.join(','));
    const geo = ev(`const q = (s) => document.querySelector(s).getBoundingClientRect(); const b = q('#dock-text'), m = q('#conn-dict-mic'), p = q('#dock-photo'), l = q('#conn-dict-lang'); return { mic: [m.width, m.height], photo: [p.width, p.height], dBottom: Math.abs(b.bottom - m.bottom), boxW: b.width, chipInActs: !!document.getElementById('conn-dict-lang').closest('.dock-acts'), chip: [l.width, l.height] };`);
    check(geo.mic[0] === geo.photo[0] && geo.mic[1] === geo.photo[1] && geo.dBottom < 2, `${name}: the mic is the photo button's size and sits on the box's bottom edge`, JSON.stringify(geo));
    check(geo.chipInActs && geo.chip[1] <= 22, `${name}: the EN chip sits in the strip above the box, beside Copy, so the box keeps its width`, JSON.stringify(geo));
    ev(`const m = document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: 5, bubbles: true })); return true;`);
    check((await msgs()).slice(-1)[0] === 'start', `${name}: a press on the mic tells Conn to start`, JSON.stringify(await msgs()));
    // Conn's side of a press: preparing, then words that settle and words that are live.
    ev(`document.getElementById('dock-text').value = 'Note: '; document.getElementById('dock-text').focus(); return true;`);
    event({ e: 'state', s: 'preparing' });
    event({ e: 'state', s: 'listening' });
    event({ e: 'text', settled: LONG.slice(0, 80), live: LONG.slice(80, 120) });
    const live1 = ev(`const m = document.querySelector('.conn-dict-mirror'), b = document.getElementById('dock-text'), cs = getComputedStyle(b); return { mirror: !!m, fill: cs.webkitTextFillColor, mic: document.getElementById('conn-dict-mic').getAttribute('data-on'), pressed: document.getElementById('conn-dict-mic').getAttribute('aria-pressed'), live: m && m.querySelector('.cd-live') ? m.querySelector('.cd-live').textContent.length : 0 };`);
    check(live1.mirror && live1.fill.includes('0, 0, 0, 0') && live1.mic === '1' && live1.pressed === 'true' && live1.live === 40, `${name}: while listening the box's own text is hidden, a mirror draws it, the mic is on`, JSON.stringify(live1));
    event({ e: 'text', settled: LONG.slice(0, 120), live: LONG.slice(120) });
    await sleep(300);
    // Line counts, not scrollHeight: a dimmed span adds about 2 px of ink to the mirror's scrollHeight, which is not a line.
    const fit1 = ev(`const m = document.querySelector('.conn-dict-mirror'), b = document.getElementById('dock-text'), cs = getComputedStyle(b); const pv = parseFloat(cs.paddingTop) + parseFloat(cs.paddingBottom); const rg = document.createRange(); rg.selectNodeContents(m); return { mLines: new Set([...rg.getClientRects()].map(q => Math.round(q.top))).size, bLines: Math.round((b.scrollHeight - pv) / parseFloat(cs.lineHeight)), mw: m.clientWidth, bw: b.clientWidth, same: m.scrollTop === b.scrollTop };`);
    const fit2 = ev(`const m = document.querySelector('.conn-dict-mirror'), b = document.getElementById('dock-text'), cs = getComputedStyle(b); const t = [...m.childNodes].find(n => n.nodeType === 3); const r = document.createRange(); r.setStart(t, 0); r.setEnd(t, 1); const x = r.getBoundingClientRect(), br = b.getBoundingClientRect(); const R = (v) => Math.round(v * 10) / 10; return { left: R(x.left - (br.left + parseFloat(cs.borderLeftWidth) + parseFloat(cs.paddingLeft))), top: R(x.top - (br.top + parseFloat(cs.borderTopWidth) + parseFloat(cs.paddingTop)) + b.scrollTop) };`);
    const fit = { ...fit1, ...fit2 };
    // The first glyph's box sits about half the leading (1.7 px at 16/1.4) under the content edge.
    check(fit.mLines === fit.bLines && fit.mw === fit.bw && Math.abs(fit.left) <= 0.5 && fit.top >= 0 && fit.top <= 3 && fit.same, `${name}: the mirror wraps like the box (same content width, same ${fit.bLines} lines, first line at the box's own offset, scrolled together; the box is at its end when the words are)`, JSON.stringify(fit));
    axi('screenshot', path.join(shots, `dictation-${name}-listening-light.png`));
    axi('emulate', '--viewport', viewport, '--color-scheme', 'dark'); await sleep(500);
    axi('screenshot', path.join(shots, `dictation-${name}-listening-dark.png`));
    axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); await sleep(300);
    ev(`document.getElementById('conn-dict-mic').dispatchEvent(new PointerEvent('pointerup', { button: 0, pointerId: 5, bubbles: true })); return true;`);
    event({ e: 'state', s: 'finishing' });
    event({ e: 'done', text: LONG });
    await sleep(300);
    const landed = ev(`const b = document.getElementById('dock-text'); return { value: b.value, mirrors: document.querySelectorAll('.conn-dict-mirror').length, fill: getComputedStyle(b).webkitTextFillColor, pressed: document.getElementById('conn-dict-mic').getAttribute('aria-pressed') };`);
    check((await msgs()).slice(-1)[0] === 'stop' && landed.value === `Note: ${LONG}` && landed.mirrors === 0 && !landed.fill.includes('0, 0, 0, 0') && landed.pressed === 'false', `${name}: release tells Conn to stop, the words land after the text that was there, the mirror is gone, the box draws its own text`, JSON.stringify({ ...landed, value: landed.value.slice(0, 30) }));
    axi('screenshot', path.join(shots, `dictation-${name}-landed-light.png`));
    // An edit of the dictated words, then Send pressed (pointer down only: the page's own Send is a click and is not made).
    ev(`const b = document.getElementById('dock-text'); b.value = b.value.replace('fm-send', 'fm-ask'); b.dispatchEvent(new Event('input', { bubbles: true })); document.getElementById('dock-send').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); return true;`);
    const settle = ev(`const m = window.__msgs.filter(x => x.type === 'settle').pop(); return m ? { start: m.start, end: m.end, cleaned: m.cleaned, edited: m.edited, hasFm: m.final.indexOf('fm-ask') > 0 && m.landed.indexOf('fm-send') > 0, landedLen: m.landed.length } : null;`);
    check(settle && settle.start === 6 && settle.end === 6 + LONG.length && settle.cleaned === false && settle.edited === true && settle.hasFm, `${name}: an edit settles as the box's text before and after, with the dictated range`, JSON.stringify(settle));
    // A suggestion card.
    event({ e: 'state', s: 'idle' });
    ev(`const b = document.getElementById('dock-text'); b.value = 'Note: ' + ${JSON.stringify(LONG)}; b.dispatchEvent(new Event('input', { bubbles: true })); return true;`);
    event({ e: 'proposal', pass: 'apple', title: 'Apple Intelligence, on this Mac', cleaned: 'x', diff: [{ op: 'keep', text: 'Ask' }, { op: 'remove', text: 'leader-demo' }, { op: 'add', text: 'leader-demo,' }, { op: 'keep', text: 'to rebase' }] });
    // The box was edited by hand above (to settle), so the page already holds a different dictated text than it landed: a proposal for it is dropped, as it should be.
    check(ev(`return document.querySelectorAll('.conn-dict-card').length;`) === 0, `${name}: a suggestion for words that were edited since is dropped`);
    ev(`document.getElementById('dock-text').value = ''; return true;`);
    event({ e: 'state', s: 'preparing' }); event({ e: 'text', settled: 'Ask leader-demo to rebase', live: '' }); event({ e: 'state', s: 'finishing' }); event({ e: 'done', text: 'Ask leader-demo to rebase' });
    event({ e: 'proposal', pass: 'apple', title: 'Apple Intelligence, on this Mac', cleaned: 'Ask leader-demo, to rebase', diff: [{ op: 'keep', text: 'Ask' }, { op: 'remove', text: 'leader-demo' }, { op: 'add', text: 'leader-demo,' }, { op: 'keep', text: 'to rebase' }] });
    event({ e: 'proposal', pass: 'haiku', title: 'Claude Haiku', cleaned: 'Ask leader-demo to rebase.', diff: [{ op: 'keep', text: 'Ask leader-demo to' }, { op: 'remove', text: 'rebase' }, { op: 'add', text: 'rebase.' }] });
    const cards = ev(`const c = [...document.querySelectorAll('.conn-dict-card')]; return { n: c.length, ins: c.map(x => x.querySelectorAll('ins').length), del: c.map(x => x.querySelectorAll('del').length), text: c[0] && c[0].textContent.slice(0, 40) };`);
    check(cards.n === 2 && cards.ins.join() === '1,1' && cards.del.join() === '1,1', `${name}: two passes show two cards with their word diffs`, JSON.stringify(cards));
    axi('screenshot', path.join(shots, `dictation-${name}-cards-light.png`));
    axi('emulate', '--viewport', viewport, '--color-scheme', 'dark'); await sleep(500);
    axi('screenshot', path.join(shots, `dictation-${name}-cards-dark.png`));
    axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); await sleep(300);
    ev(`document.querySelector('.conn-dict-card .cd-use').click(); return true;`);
    const used = ev(`return { value: document.getElementById('dock-text').value, cards: document.querySelectorAll('.conn-dict-card').length };`);
    check(used.value === 'Ask leader-demo, to rebase' && used.cards === 0, `${name}: Use it puts the suggestion in the box and closes the cards`, JSON.stringify(used));
    ev(`const b = [...document.querySelectorAll('#conn-dict-note button')].pop(); b.click(); return true;`);
    check(ev(`return document.getElementById('dock-text').value;`) === 'Ask leader-demo to rebase', `${name}: one Undo brings the dictated words back`);
    // Escape during a press gives the box back.
    ev(`document.getElementById('dock-text').value = 'keep this'; return true;`);
    event({ e: 'state', s: 'preparing' }); event({ e: 'text', settled: 'words that go', live: '' });
    ev(`window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })); return true;`);
    check((await msgs()).slice(-1)[0] === 'cancel' && ev(`return document.getElementById('dock-text').value;`) === 'keep this' && ev(`return document.querySelectorAll('.conn-dict-mirror').length;`) === 0, `${name}: Escape tells Conn to cancel and gives the box back as it was`);
    // Hands-free: a tap on the mic is down and up 80 ms apart by the page's own clock. The page reports both with how long the button was down; Conn's stand-in answers like Conn's
    // machine does (the press began on the first message, the tap made it hands-free). The page only draws what it is told and never decides the mode itself.
    // Down and up in one script call, the up's own time set exactly `ms` after the down's: the page measures the two events' times, so a busy Mac cannot make a tap a hold.
    const tapJS = (id, ms) => `window.__msgs.length = 0; const m = document.getElementById('conn-dict-mic'); const d = new PointerEvent('pointerdown', { button: 0, pointerId: ${id}, bubbles: true }); const u = new PointerEvent('pointerup', { button: 0, pointerId: ${id}, bubbles: true }); Object.defineProperty(u, 'timeStamp', { value: d.timeStamp + ${ms} }); m.dispatchEvent(d); m.dispatchEvent(u); return true;`;
    const sent = () => ev(`return window.__msgs.map(m => ({ t: m.type, held: m.held }));`);
    const micGeo = () => ev(`const r = document.getElementById('conn-dict-mic').getBoundingClientRect(); return [r.width, r.height, Math.round(r.top), Math.round(r.left)];`);
    const idleGeo = await micGeo();
    ev(`document.getElementById('dock-text').value = 'Note: '; return true;`);
    ev(tapJS(31, 80)); await sleep(500);
    const tap = await sent();
    check(tap.length === 2 && tap[0].t === 'start' && tap[1].t === 'stop' && typeof tap[1].held === 'number' && tap[1].held < 300, `${name}: a tap on the mic says start, then stop with how long it was down (under 300 ms)`, JSON.stringify(tap));
    event({ e: 'state', s: 'preparing', hands: false });
    event({ e: 'state', s: 'preparing', hands: true });
    event({ e: 'state', s: 'listening', hands: true });
    event({ e: 'text', settled: LONG.slice(0, 80), live: LONG.slice(80, 120) });
    const free = ev(`const m = document.getElementById('conn-dict-mic'), n = document.getElementById('conn-dict-note'), cs = getComputedStyle(m); return { hands: m.getAttribute('data-hands'), on: m.getAttribute('data-on'), pressed: m.getAttribute('aria-pressed'), label: m.getAttribute('aria-label'), title: m.title, note: n.hidden ? '' : n.textContent, anim: cs.animationName, ring: cs.boxShadow, overflow: document.documentElement.scrollWidth - window.innerWidth, mirrors: document.querySelectorAll('.conn-dict-mirror').length };`);
    check(free.hands === '1' && free.on === '1' && free.pressed === 'true' && free.label === 'Stop dictation' && free.mirrors === 1 && /hands-free/i.test(free.note) && free.note.includes('⌘⇧Space') && /Click to stop/.test(free.title), `${name}: told it is hands-free, the mic is lit, labelled Stop dictation, and a note says how to stop`, JSON.stringify(free));
    check(free.anim === 'cd-ring' && free.ring !== 'none' && free.overflow <= 0, `${name}: the hands-free ring is a pulsing shadow (no layout change, no horizontal scroll)`, JSON.stringify(free));
    check(JSON.stringify(await micGeo()) === JSON.stringify(idleGeo), `${name}: the mic keeps its size and place in hands-free`, JSON.stringify([idleGeo, await micGeo()]));
    ev(`document.getElementById('dock-text').value = 'Note: ' + ${JSON.stringify(LONG.slice(0, 120))}; return true;`);
    axi('screenshot', path.join(shots, `dictation-${name}-handsfree-light.png`));
    axi('emulate', '--viewport', viewport, '--color-scheme', 'dark'); await sleep(500);
    // The scheme changes while hands-free is on (it may be on for minutes): the mirror and the caret follow the box's own colour, so the words stay readable.
    const darkInk = ev(`const b = document.getElementById('dock-text'), m = document.querySelector('.conn-dict-mirror'); return { box: getComputedStyle(b).color, mirror: getComputedStyle(m).color, caret: getComputedStyle(b).caretColor };`);
    check(darkInk.box === darkInk.mirror && darkInk.caret === darkInk.box, `${name}: a scheme change during hands-free keeps the mirror and the caret in the box's colour`, JSON.stringify(darkInk));
    axi('screenshot', path.join(shots, `dictation-${name}-handsfree-dark.png`));
    axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); await sleep(300);
    // A long press: the window is resized while hands-free is on, and the mirror must stay on the box.
    event({ e: 'text', settled: LONG.slice(0, 80), live: LONG.slice(80, 120) });
    const view = viewport.split('x');
    axi('emulate', '--viewport', `${Number(view[0]) + 60}x${view[1]}x1`, '--color-scheme', 'light'); await sleep(600);
    const fitMoved = ev(`const m = document.querySelector('.conn-dict-mirror').getBoundingClientRect(), b = document.getElementById('dock-text').getBoundingClientRect(); const R = (v) => Math.round(v * 10) / 10; return { dl: R(m.left - b.left), dt: R(m.top - b.top), dw: R(m.width - b.width), dh: R(m.height - b.height) };`);
    axi('emulate', '--viewport', viewport, '--color-scheme', 'light'); await sleep(600);
    const fitBack = ev(`const m = document.querySelector('.conn-dict-mirror').getBoundingClientRect(), b = document.getElementById('dock-text').getBoundingClientRect(); const R = (v) => Math.round(v * 10) / 10; return { dl: R(m.left - b.left), dt: R(m.top - b.top), dw: R(m.width - b.width), dh: R(m.height - b.height) };`);
    check(Object.values(fitMoved).every((v) => Math.abs(v) <= 0.5) && Object.values(fitBack).every((v) => Math.abs(v) <= 0.5), `${name}: when the window is resized during hands-free the mirror stays exactly on the box`, JSON.stringify({ fitMoved, fitBack }));
    // A note that arrives while hands-free is on (Conn says what it learned) shows for its few seconds and the hint that says how to stop comes back, because the mic is still open.
    event({ e: 'note', text: 'Learned "a" as b. Dictation menu, Forget Learned Words, undoes it.', warn: false });
    const noteNow = ev(`const n = document.getElementById('conn-dict-note'); return n.hidden ? '' : n.textContent;`);
    await sleep(4600);
    const noteLater = ev(`const n = document.getElementById('conn-dict-note'); return n.hidden ? '' : n.textContent;`);
    check(noteNow.startsWith('Learned') && /hands-free/i.test(noteLater) && noteLater.includes('\u2318\u21e7Space'), `${name}: a note during hands-free shows, then the hint that says how to stop comes back`, JSON.stringify({ noteNow, noteLater }));
    // A click while hands-free is on is a start to Conn's machine (it reads it as the stop); the page then shows the press finishing and landing.
    ev(tapJS(32, 80)); await sleep(500);
    const tapStop = await sent();
    check(tapStop.length === 2 && tapStop[0].t === 'start' && tapStop[1].t === 'stop' && tapStop[1].held < 300, `${name}: a click on the mic while hands-free is on says start then stop, for Conn to read as the stop`, JSON.stringify(tapStop));
    event({ e: 'state', s: 'finishing', hands: false });
    event({ e: 'done', text: LONG });
    await sleep(300);
    const off = ev(`const m = document.getElementById('conn-dict-mic'), n = document.getElementById('conn-dict-note'); return { hands: m.getAttribute('data-hands'), on: m.getAttribute('data-on'), pressed: m.getAttribute('aria-pressed'), label: m.getAttribute('aria-label'), note: n.hidden ? '' : n.textContent, mirrors: document.querySelectorAll('.conn-dict-mirror').length, value: document.getElementById('dock-text').value.slice(0, 6) };`);
    check(off.hands === '0' && off.on === '0' && off.pressed === 'false' && off.label === 'Dictate' && off.note === '' && off.mirrors === 0 && off.value === 'Note: ', `${name}: when the press ends the ring, the label and the hands-free note go, and the words are in the box`, JSON.stringify(off));
    // A hold is push to talk: the page reports how long, over 300 ms, and shows no hands-free.
    ev(tapJS(33, 450)); await sleep(900);
    const hold = await sent();
    check(hold.length === 2 && hold[0].t === 'start' && hold[1].t === 'stop' && hold[1].held >= 300 && hold[1].held < 3000, `${name}: a hold on the mic reports 300 ms or more`, JSON.stringify(hold));
    event({ e: 'state', s: 'preparing', hands: false }); event({ e: 'state', s: 'listening', hands: false });
    const heldState = ev(`const n = document.getElementById('conn-dict-note'); return { hands: document.getElementById('conn-dict-mic').getAttribute('data-hands'), on: document.getElementById('conn-dict-mic').getAttribute('data-on'), note: n.hidden ? '' : n.textContent };`);
    check(heldState.hands === '0' && heldState.on === '1' && !/hands-free/i.test(heldState.note), `${name}: a held press shows no hands-free state`, JSON.stringify(heldState));
    event({ e: 'state', s: 'idle' });
    // A pointer that is taken away mid-press has no honest length: the page says stop with no number, which Conn reads as a hold.
    ev(`window.__msgs.length = 0; const m = document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: 34, bubbles: true })); m.dispatchEvent(new PointerEvent('pointercancel', { button: 0, pointerId: 34, bubbles: true })); return true;`);
    const lost = await sent();
    check(lost.length === 2 && lost[1].t === 'stop' && lost[1].held === undefined, `${name}: a pointer that is cancelled mid-press says stop with no length`, JSON.stringify(lost));
    event({ e: 'state', s: 'idle' });
    // Escape cancels hands-free like any press.
    ev(`document.getElementById('dock-text').value = 'keep this'; return true;`);
    event({ e: 'state', s: 'preparing', hands: true }); event({ e: 'state', s: 'listening', hands: true }); event({ e: 'text', settled: 'words that go', live: '' });
    ev(`window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })); return true;`);
    const esc = ev(`const m = document.getElementById('conn-dict-mic'), n = document.getElementById('conn-dict-note'); return { last: window.__msgs[window.__msgs.length - 1].type, value: document.getElementById('dock-text').value, hands: m.getAttribute('data-hands'), note: n.hidden ? '' : n.textContent, mirrors: document.querySelectorAll('.conn-dict-mirror').length };`);
    check(esc.last === 'cancel' && esc.value === 'keep this' && esc.hands === '0' && esc.note === '' && esc.mirrors === 0, `${name}: Escape in hands-free tells Conn to cancel and gives the box back`, JSON.stringify(esc));
    // Enter in the box and a click on Send while hands-free is on stop it and are not passed on: the reader's own handlers would send what the box holds so far.
    for (const [what, js] of [['Enter in the box', `const b = document.getElementById('dock-text'); const k = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }); b.dispatchEvent(k); return k.defaultPrevented;`], ['Send', `const s = document.getElementById('dock-send'); let reached = false; const peek = () => { reached = true; }; s.addEventListener('click', peek); s.click(); s.removeEventListener('click', peek); return !reached;`]]) {
      ev(`document.getElementById('dock-text').value = ''; window.__msgs.length = 0; return true;`);
      event({ e: 'state', s: 'preparing', hands: true }); event({ e: 'state', s: 'listening', hands: true }); event({ e: 'text', settled: 'Please send this', live: '' });
      const held = ev(js);
      const enter = ev(`return { last: window.__msgs[window.__msgs.length - 1].type, value: document.getElementById('dock-text').value };`);
      check(held === true && enter.last === 'finish' && enter.value === 'Please send this', `${name}: ${what} while hands-free is on asks Conn to finish, is stopped before the page's own handler, and the box keeps its words`, JSON.stringify({ held, ...enter }));
      event({ e: 'state', s: 'finishing', hands: false }); event({ e: 'done', text: 'Please send this' });
      await sleep(200);
    }
    // A page that has no message box cannot show a press: it tells Conn to cancel at once, so the microphone is never left open behind a page that says nothing.
    ev(`document.getElementById('dock-text').id = 'dock-text-away'; window.__msgs.length = 0; return true;`);
    event({ e: 'state', s: 'preparing', hands: true });
    const noBox = ev(`return { last: window.__msgs.map(m => m.type), hands: document.getElementById('conn-dict-mic').getAttribute('data-hands') };`);
    ev(`document.getElementById('dock-text-away').id = 'dock-text'; return true;`);
    check(noBox.last.join() === 'cancel' && noBox.hands === '0', `${name}: a press Conn starts on a page with no message box is cancelled at once`, JSON.stringify(noBox));
    // The names are asked of the page's own server with the page's token, in the background.
    const f = ev(`return window.__fetches;`);
    check(f.some((x) => x.u.endsWith('/api/transcript-reader/registered-sessions') && x.t), `${name}: the registered session names are fetched with the page's token, not on the press path`, JSON.stringify(f));
    // Chip: click switches and tells Conn.
    ev(`document.getElementById('conn-dict-lang').click(); return true;`);
    const chip = ev(`return { t: document.getElementById('conn-dict-lang').textContent, last: window.__msgs[window.__msgs.length - 1] };`);
    check(chip.t === 'VI' && chip.last.type === 'lang' && chip.last.lang === 'vi', `${name}: the chip switches to VI and tells Conn`, JSON.stringify(chip));
  }

  check(logged() === sentBefore, 'nothing was sent to the lab pane by any of it');
  finish(stop);
})().catch((e) => { process.stdout.write(`FAIL  ${e.stack || e.message}\n`); try { stopLab(); } catch (x) { /* gone */ } process.exit(1); });
