'use strict';
// The committed manifest is the page's manifest, and the reader of the page reads what it says it reads. Run: node --test tools/parity-manifest.test.js
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { manifest, swift, SLOTS, PAGE } = require('./parity-manifest');

const ROOT = path.join(__dirname, '..');
const DATA = 'Tests/ConnReaderTests/ParityManifestData.swift';
const REGENERATE = `node tools/parity-manifest.js "$(git rev-parse --show-toplevel)" --swift > ${DATA}`;
const now = manifest(ROOT);
const find = (m, from, word) => m.controls.filter((c) => c.from === from && c.text.split(' | ').includes(word));

const scratch = [];
const folder = () => { const root = fs.mkdtempSync(path.join(os.tmpdir(), 'parity-manifest-')); scratch.push(root); fs.mkdirSync(path.join(root, PAGE), { recursive: true }); return root; };
test.after(() => scratch.forEach((root) => fs.rmSync(root, { recursive: true, force: true })));

// A copy of the page's sources with one change, in a scratch folder. The real files are only read.
function changed(name, from, to) {
  const root = folder();
  for (const file of ['template.html', ...Object.values(SLOTS)]) {
    let text = fs.readFileSync(path.join(ROOT, PAGE, file), 'utf8');
    if (file === name) {
      assert.ok(text.includes(from), `${name} no longer has ${from}`);
      text = text.replace(from, to);
    }
    fs.writeFileSync(path.join(root, PAGE, file), text);
  }
  return manifest(root);
}

test('the committed manifest matches the page', () => {
  assert.strictEqual(fs.readFileSync(path.join(ROOT, DATA), 'utf8'), swift(now), `the page's controls changed: run ${REGENERATE} and read the diff`);
});

test('a parser that reads nothing cannot pass', () => {
  // A few under what the script finds (2026-12-19).
  assert.ok(now.controls.length >= 380, `only ${now.controls.length} entries`);
  assert.ok(now.controls.filter((c) => c.kind === 'button').length >= 135);
  assert.ok(now.controls.filter((c) => c.kind === 'key').length >= 28);
});

test('ids are unique and every entry has words', () => {
  assert.strictEqual(new Set(now.controls.map((c) => c.id)).size, now.controls.length);
  for (const c of now.controls) assert.ok(c.text || c.title || c.aria, c.id);
});

// What a person reads on the page, taken from the parity ledger (parity.md rows 5, 7, 14, 17 and 32), not from the parser.
test('the controls the parity ledger names are in the manifest', () => {
  for (const [from, word] of [['replyCard', 'Reply'], ['replyCard', 'Show full reply ({…} words)'], ['pinButton', 'Pin'], ['hideButton', 'Hide'], ['header', '↑ You'],
    ['header', 'You ↓'], ['header', 'Ask ↓'], ['renderReader', 'Your previous'], ['renderReader', 'Next ask ↓'], ['dock', 'Send'], ['dock', 'Add'],
    ['verdictChip', 'Needs you'], ['copySelectionToggle', 'Copy on select']]) {
    assert.ok(find(now, from, word).length, `${from}: ${word}`);
  }
  for (const key of ['j', 'k', 'n', 'q', 'w', '/']) assert.ok(now.controls.some((c) => c.kind === 'key' && c.from === 'page' && c.key === key), `key ${key}`);
  assert.ok(now.controls.some((c) => c.kind === 'key' && c.key === 'Cmd+Enter'), 'Cmd+Enter');
  assert.deepStrictEqual(find(now, 'header', 'You ↓').map((c) => c.key), ['j']);
});

test('a changed word, a new control and a changed tooltip in the page each change the manifest', () => {
  const word = changed('template.html', '$("button", "reply-to", "Reply")', '$("button", "reply-to", "Answer")');
  assert.strictEqual(find(word, 'replyCard', 'Answer').length, 1);
  assert.strictEqual(find(word, 'replyCard', 'Reply').length, 0);
  const added = changed('template.html', 'card.append(who);\n    if (fix)', 'who.append($("button", "x", "Share"));\n    card.append(who);\n    if (fix)');
  assert.strictEqual(find(added, 'replyCard', 'Share').length, 1);
  assert.strictEqual(added.controls.length, now.controls.length + 1);
  const tip = changed('template.html', 'title="Previous message from you (k)"', 'title="Back to what you said (k)"');
  assert.notStrictEqual(swift(tip), swift(now));
});

test('a script slot the manifest does not know stops it', () => {
  assert.throws(() => changed('template.html', '/*__FIND__*/', '/*__FIND__*/\n  /*__BRAND_NEW__*/'), /__BRAND_NEW__/);
});

// The reader of the script on a page small enough to know by heart.
test('names, helpers, painters and keys are read the way the script reads them', () => {
  const root = folder();
  fs.writeFileSync(path.join(root, PAGE, 'template.html'), [
    '<header class="bar" id="bar"><button id="go" title="Go on (g)">Go</button></header>',
    '<div class="dock" id="dock"><textarea id="box" placeholder="Say"></textarea></div>',
    '<script id="payload" type="application/json">__PAYLOAD__</script>',
    '<script>',
    'const one = () => { const b = $("button", "a", "One"); b.title = `First of ${n}`; return b; };',
    'const two = () => { const b = $("button", "b"); paint(b); return b; };',
    'function paint(btn) { btn.textContent = on ? "Off" : "On"; }',
    'function many() { const act = (label, tip) => { const x = $("button", null, label); x.title = tip; return x; }; return [act("Yes", "Say yes"), act("No", "Say no")]; }',
    'const go = document.getElementById("go"); function later() { dom.text(go, "Going"); }',
    'function hole() { return $("button", "c", someWords); }',
    'window.addEventListener("keydown", e => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && !e.shiftKey) send(); });',
    '</script>',
  ].join('\n'));
  const m = manifest(root);
  const line = (c) => [c.from, c.kind, c.text, c.title, c.key].join(' / ');
  assert.deepStrictEqual(m.controls.map(line).sort(), [
    'dock / placeholder / Say /  / ',
    'header / button / Go | Going / Go on (g) / g',
    'many / button / No / Say no / ',
    'many / button / Yes / Say yes / ',
    'one / button / One / First of {…} / ',
    'page / key / Cmd+Enter /  / Cmd+Enter',
    'two / button / Off | On /  / ',
  ]);
  assert.deepStrictEqual(m.unreadable, [{ from: 'hole', kind: 'button', code: 'someWords' }]);
});

// parity-exceptions.md names manifest ids by hand or by a slice's edit: a line for a control that is gone, or written twice, hides nothing.
test('every exception line names one control of the manifest, once, in the agreed form', () => {
  const text = fs.readFileSync(path.join(ROOT, 'docs/parity-exceptions.md'), 'utf8');
  const lines = text.split('```text\n')[1].split('\n```')[0].split('\n');
  const ids = new Set(now.controls.map((c) => c.id));
  const seen = new Set();
  for (const line of lines) {
    const [id, status, row] = line.split(' | ');
    assert.ok(ids.has(id), `${id}: no such control in the manifest; remove the line or use the control's new id`);
    assert.ok(!seen.has(id), `${id}: two lines`);
    seen.add(id);
    assert.match(status, /^(pending (Q\d+|D\d+|E\d+|X\d+|T|unowned)|decided [A-Z][A-Za-z0-9]*(-\d+)?)$/, line);
    assert.match(row || '', /^(\d+|-)$/, line);
  }
});

// The cases a review found the reader of the script missing (2026-12-19): each was silent, with no entry and nothing under `unreadable`.
test('same-named helpers, label functions, buttons in strings, twins and the keys of unnamed handlers are read', () => {
  const root = folder();
  fs.writeFileSync(path.join(root, PAGE, 'template.html'), [
    '<header class="bar" id="bar"></header>',
    '<button id="float" hidden>Comment here</button>',
    '<div class="dock" id="dock"></div>',
    '<script id="payload" type="application/json">__PAYLOAD__</script>',
    '<script>',
    'function first() { const button = (label) => { const b = $("button", "a", label); return b; }; return button("Clear mark"); }',
    'function second() { const button = (label) => { const b = $("button", "b", label); return b; }; return button("Send now"); }',
    'const queueLabel = () => n ? `Queue · ${n}` : "Queue";',
    'function pills() { const q = $("button", "c", queueLabel()); q.title = "Waiting"; }',
    'function box() { return `<button type="button" title="Copy this">${icon}</button>`; }',
    'function twins() { const a = $("button", "d", "Again"); a.title = "Read it"; const b = $("button", "d", "Again"); b.title = "Send it"; }',
    'function dynamic() { const c = $("button", "e", words); c.title = "Has a tooltip"; }',
    'sq("input").addEventListener("keydown", e => { if (e.key === "Enter") step(e.shiftKey ? -1 : 1); });',
    'document.addEventListener("keydown", e => { if (!(e.metaKey || e.ctrlKey)) return; const key = e.key.toLowerCase(); if (key === "f") open(e.shiftKey ? 1 : 0); });',
    'window.addEventListener("keydown", e => { if (e.ctrlKey && (e.key === "n" || e.key === "p")) return e.key === "n" ? 1 : 2; });',
    '</script>',
  ].join('\n'));
  const m = manifest(root);
  const ids = m.controls.map((c) => c.id);
  for (const id of ['first.clear-mark', 'second.send-now', 'pills.queue', 'box.copy-this', 'twins.again', 'twins.again.send-it', 'overlay.comment-here']) {
    assert.ok(ids.includes(id), `${id} in ${ids}`);
  }
  assert.strictEqual(m.controls.find((c) => c.id === 'pills.queue').text, 'Queue · {…} | Queue');
  assert.deepStrictEqual(m.controls.filter((c) => c.kind === 'key').map((c) => c.key).sort(), ['Cmd+Shift+f', 'Cmd+f', 'Ctrl+n', 'Ctrl+p', 'Enter', 'Shift+Enter']);
  assert.ok(m.unreadable.some((u) => u.from === 'dynamic' && u.code === 'words'), JSON.stringify(m.unreadable));
});

// Found by the second review (2026-12-19): elements made without `$`, the page's own element accessor, and the order of what different shapes build.
test('other element makers, accessors, controls kept on an object and source order are read', () => {
  const root = folder();
  fs.writeFileSync(path.join(root, PAGE, 'template.html'), [
    '<header class="bar" id="bar"></header>',
    '<div class="dock" id="dock"><button id="dock-send">Send</button><textarea id="dock-text" placeholder="Message"></textarea></div>',
    '<script id="payload" type="application/json">__PAYLOAD__</script>',
    '<script>',
    'const dock = id => document.getElementById("dock-" + id);',
    'function draw() { dom.text(dock("send"), held ? "Undo" : "Send"); dom.prop(dock("text"), "placeholder", `Message ${name}`); }',
    'const el = (tag, cls, text) => { const node = document.createElement(tag); node.textContent = text; return node; };',
    'function card() { const h = el("h2", null, "Locked"); const open = el("button", null, "Open"); const no = doc.createElement("button"); no.textContent = "Cancel"; label.append(document.createTextNode("Remember me")); }',
    'function pill() { const btn = $("button", "q"); marks.set(card, { button: btn }); }',
    'function paint() { const mark = marks.get(card); mark.button.textContent = on ? "Done" : "Queue"; }',
    'function sheet() { const row = (label) => { const b = $("button", "r", label); return b; }; $("button", "x", "First"); row("Second"); $("button", "x", "Third"); }',
    '</script>',
  ].join('\n'));
  const m = manifest(root);
  const byId = Object.fromEntries(m.controls.map((c) => [c.id, c]));
  assert.strictEqual(byId['dock.send'].text, 'Send | Undo');
  assert.strictEqual(byId['dock.message'].text, 'Message | Message {…}');
  assert.deepStrictEqual(m.controls.filter((c) => c.from === 'card').map((c) => [c.kind, c.text]),
    [['status', 'Locked'], ['button', 'Open'], ['button', 'Cancel'], ['status', 'Remember me']]);
  assert.strictEqual(byId['pill.done'].text, 'Done | Queue');
  assert.deepStrictEqual(m.controls.filter((c) => c.from === 'sheet').map((c) => c.text), ['First', 'Second', 'Third']);
  assert.ok(!m.controls.some((c) => c.from === 'draw' || c.from === 'paint'), JSON.stringify(m.controls));
});

// Found by the pipeline's review (2026-12-19): words that reach the page through a function's parameter, or are written in a helper's own body.
test('words given to a function, and a helper\'s own later words, are read, and a call that cannot be read is listed', () => {
  const root = folder();
  fs.writeFileSync(path.join(root, PAGE, 'template.html'), [
    '<header class="bar" id="bar"></header>',
    '<div class="dock" id="dock"></div>',
    '<script id="payload" type="application/json">__PAYLOAD__</script>',
    '<script>',
    'function toast(text, next) { node.replaceChildren($("span", null, text)); if (next) node.append($("button", null, next.label)); }',
    'function undo() { toast("Put back."); toast(left ? `Done · ${left} left` : "Done · queue empty", { label: "Next" }); toast(refusal); }',
    'function ask() { const msg = $("p", "m"); const say = text => { msg.textContent = text; }; say("No answer."); say(reason(r)); }',
    'function download(label) { const b = $("button", "btn", label); b.addEventListener("click", () => { b.textContent = "Downloading…"; b.setAttribute("aria-label", `Busy: ${label}`); }); return b; }',
    'function sheet() { return [download("Try again"), download(other)]; }',
    '</script>',
  ].join('\n'));
  const m = manifest(root);
  assert.deepStrictEqual(m.controls.map((c) => [c.from, c.kind, c.text, c.aria].join(' / ')).sort(), [
    'ask / status / No answer. / ',
    'sheet / button / Downloading… / Busy: {…}',
    'sheet / button / Try again | Downloading… / Busy: Try again',
    'undo / status / Done · {…} left | Done · queue empty / ',
    'undo / status / Put back. / ',
  ]);
  assert.deepStrictEqual(m.unreadable.map((u) => `${u.from}: ${u.code}`).sort(), ['ask: reason(r)', 'sheet: other', 'undo: refusal', 'undo: { label: "Next" }']);
});

// Found by the pipeline's review (2026-12-19): a rewording of words a `const` or a function holds left the manifest as it was. The oracle: what the person would read.
test('words held in a const or returned by a function are read, and a call that cannot be read is listed without its comments', () => {
  const root = folder();
  fs.writeFileSync(path.join(root, PAGE, 'template.html'), [
    '<header class="bar" id="bar"></header>',
    '<div class="dock" id="dock"></div>',
    '<script id="payload" type="application/json">__PAYLOAD__</script>',
    '<script>',
    'function sheet() { const label = ran ? "Command" : "Input"; return $("button", "a", label); }',
    'function box() { const label = open => open ? "Hide earlier" : `${n} earlier`; const b = $("button", "b", ""); b.textContent = label(false); }',
    'function fold() { const tip = folded ? "Show all" : "Fold"; const b = $("button", "c", "More"); b.title = tip; }',
    'function many() { const count = list.length + (one ? 1 : 0); return $("button", "d", `Send ${count}`); }',
    'function pick() { return $("button", "e", names[/* the chosen one */ at]); }',
    '</script>',
  ].join('\n'));
  const m = manifest(root);
  assert.deepStrictEqual(m.controls.map((c) => [c.from, c.text, c.title].join(' / ')).sort(), [
    'box / Hide earlier | {…} earlier / ',
    'fold / More / Show all | Fold',
    'many / Send {…} / ',
    'sheet / Command | Input / ',
  ]);
  assert.deepStrictEqual(m.unreadable.filter((u) => u.from === 'pick'), [{ from: 'pick', kind: 'button', code: 'names[ at]' }]);
});
