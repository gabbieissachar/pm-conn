'use strict';

// Tests for what the reader page's permission-ask card says (prototype/askcards.js) and for what the page does with it. The helper file runs
// in a bare sandbox; the page's own ask section runs with live.js on a stand-in DOM and fetch (no browser, no server). Run from the repo root:
//   node --test setup/transcript-reader/askcards.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const prototype = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const { ASK_UNDO_SECONDS, askTitle, askFields, askOutcome, askPlace, asksOf, askBlockedReason, askKind, askQuestions, askHeading, askDraft, askAnswers, askDoing } = vm.runInNewContext(
  prototype('askcards.js') + '\n({ ASK_UNDO_SECONDS, askTitle, askFields, askOutcome, askPlace, asksOf, askBlockedReason, askKind, askQuestions, askHeading, askDraft, askAnswers, askDoing })');

const t = (at) => 'T' + at;
// the sandbox's arrays and objects belong to another realm, which deepEqual tells apart; a JSON round trip brings them home
const plain = (value) => JSON.parse(JSON.stringify(value));

test('the Undo window of an answer is 3 seconds', () => assert.equal(ASK_UNDO_SECONDS, 3));

test('the title says what Claude asks to do, by the tool, and names a tool it does not know as it is called', () => {
  assert.equal(askTitle('Bash'), 'Claude asks to run a command');
  assert.equal(askTitle('WebFetch'), 'Claude asks to fetch a web page');
  assert.equal(askTitle('Edit'), 'Claude asks to edit a file');
  assert.equal(askTitle('mcp__slack__slack_send_message'), 'Claude asks to use slack_send_message (from slack)');
  assert.equal(askTitle('SomethingNew'), 'Claude asks to use SomethingNew');
  assert.equal(askTitle(''), 'Claude asks to use a tool');
});

test('every key of the input is a field, the main ones first, and a long or multi-line value is a block that is never cut', () => {
  const long = 'x'.repeat(5000);
  const fields = askFields({ timeout: 30000, description: 'Run the build', command: 'cd /work && make\nmake test', extra_unknown: { a: [1, 2] }, long });
  assert.deepEqual(plain(fields.map((f) => f.key)), ['command', 'description', 'timeout', 'extra_unknown', 'long']);
  const byKey = Object.fromEntries(fields.map((f) => [f.key, f]));
  assert.equal(byKey.command.block, true, 'a command with a line break is a block');
  assert.equal(byKey.command.text, 'cd /work && make\nmake test', 'the whole of it');
  assert.equal(byKey.command.code, true);
  assert.equal(byKey.description.block, false, 'a short line sits beside its name');
  assert.equal(byKey.description.code, false);
  const one = Object.fromEntries(askFields({ command: 'ls', file_path: '/a/b.md', url: 'https://x.test/', query: 'cats' }).map((f) => [f.key, f]));
  assert.deepEqual(plain([one.command.block, one.command.code]), [true, true], 'even a one-word command is a block in the monospace face');
  assert.deepEqual(plain([one.file_path.block, one.file_path.code, one.url.code, one.query.code]), [false, true, true, false], 'a path or a link is one line in the monospace face');
  assert.equal(byKey.long.text.length, 5000, 'a long value is not cut');
  assert.equal(byKey.long.block, true);
  assert.equal(byKey.timeout.text, '30000');
  assert.equal(byKey.extra_unknown.text, JSON.stringify({ a: [1, 2] }, null, 2), 'an object is shown whole as JSON');
  assert.equal(byKey.extra_unknown.block, true);
});

test('an input with nothing, or not an object, shows no fields instead of failing', () => {
  assert.deepEqual(plain(askFields({})), []);
  assert.deepEqual(plain(askFields(null)), []);
  assert.deepEqual(plain(askFields('x')), []);
});

test('what an answered record says, and in which tone', () => {
  assert.deepEqual(plain(askOutcome({ state: 'allowed', answered_at: 5, at: 1 }, t)), { tone: 'ok', say: 'Answered: Allowed once · T5' });
  assert.deepEqual(plain(askOutcome({ state: 'denied', answered_at: 6, at: 1 }, t)), { tone: 'no', say: 'Answered: Denied · T6' });
  assert.match(askOutcome({ state: 'elsewhere', ended_at: 7, at: 1 }, t).say, /^Answered in the pane, not here · T7$/);
  assert.match(askOutcome({ state: 'expired', ended_at: 8, at: 1 }, t).say, /prompt took over/);
  assert.match(askOutcome({ state: 'gone', ended_at: 9, at: 1 }, t).say, /restarted/);
  assert.equal(askOutcome({ state: 'open', at: 1 }, t).tone, 'open');
});

test('a record goes after the last turn that began at or before it, or first when it came before them all', () => {
  const turns = [{ at: 100 }, { at: 200 }, { at: 300 }, { at: 0 }];
  assert.equal(askPlace(turns, 50), -1);
  assert.equal(askPlace(turns, 100), 0);
  assert.equal(askPlace(turns, 250), 1);
  assert.equal(askPlace(turns, 9999), 2, 'a turn with no time is never the place');
  assert.equal(askPlace([], 5), -1);
});

test('the records of a conversation are those of any of its sessions (a /clear starts a new one), oldest first', () => {
  const asks = [{ id: 'b', session: 'S2', at: 20 }, { id: 'a', session: 'S1', at: 10 }, { id: 'x', session: 'S9', at: 5 }, { id: 'c', session: 'S2', at: 20 }];
  assert.deepEqual(plain(asksOf(asks, ['S1', 'S2']).map((a) => a.id)), ['a', 'b', 'c']);
  assert.deepEqual(plain(asksOf(undefined, ['S1'])), []);
});

test('what Send says at a permission prompt: answer the ask above when it is on the page, Herdr\'s pane otherwise', () => {
  assert.match(askBlockedReason('alpha', { kind: 'permission' }), /Answer it above \(Allow once or Deny\)/);
  assert.match(askBlockedReason('alpha', { tool: 'Bash' }), /Allow once or Deny/, 'a record of an older server has no kind');
  assert.match(askBlockedReason('alpha', null), /Answer it in Herdr first\./);
  assert.match(askBlockedReason('alpha', { kind: 'question' }), /Answer the question above/);
  assert.match(askBlockedReason('alpha', { kind: 'plan' }), /approve its plan\. Answer it above/);
});

const QUESTIONS = { questions: [
  { question: 'Which store?', header: 'Store', options: [{ label: 'SQLite', description: 'One file', preview: 'CREATE TABLE a(b);' }, { label: 'Postgres' }] },
  { question: 'Which checks, if any?', multiSelect: true, options: [{ label: 'lint' }, { label: 'unit' }, { label: 'e2e' }] },
] };

test('which card an ask is, and what its question card shows: every question and option with its description and preview', () => {
  assert.deepEqual(plain([askKind({ kind: 'question' }), askKind({ kind: 'plan' }), askKind({ kind: 'permission' }), askKind({}), askKind(null)]), ['question', 'plan', 'permission', 'permission', 'permission']);
  const questions = plain(askQuestions(QUESTIONS));
  assert.deepEqual(questions[0], { question: 'Which store?', header: 'Store', multi: false, options: [{ label: 'SQLite', description: 'One file', preview: 'CREATE TABLE a(b);' }, { label: 'Postgres', description: '', preview: '' }] });
  assert.equal(questions[1].multi, true);
  for (const input of [null, {}, { questions: [] }, { questions: 'x' }, { questions: [{ options: [] }] }, { questions: [{ question: 'q' }] }]) assert.equal(askQuestions(input), null, JSON.stringify(input));
  assert.equal(askHeading({ kind: 'question', input: QUESTIONS }), 'Claude asks you 2 questions');
  assert.equal(askHeading({ kind: 'question', input: { questions: [QUESTIONS.questions[0]] } }), 'Claude asks you a question');
  assert.equal(askHeading({ kind: 'plan', input: {} }), 'Claude asks you to approve its plan');
  assert.equal(askHeading({ kind: 'permission', tool: 'Bash' }), 'Claude asks to run a command');
});

test('answers can be sent only when every question has one: one for a single choice, at least one for several, and words for a ticked "Something else"', () => {
  const questions = askQuestions(QUESTIONS);
  const draft = (more) => ({ ...askDraft(), ...more });
  const answers = (a, b) => plain(askAnswers(questions, [draft(a), draft(b)]));
  assert.deepEqual(answers({ picks: [1] }, { picks: [2, 0] }), [{ picks: [1] }, { picks: [0, 2] }]);
  assert.deepEqual(answers({ useOther: true, other: '  DuckDB ' }, { picks: [1], useOther: true, other: 'fuzz' }), [{ picks: [], other: 'DuckDB' }, { picks: [1], other: 'fuzz' }]);
  assert.deepEqual(answers({ picks: [0], other: 'typed, then an option chosen' }, { picks: [0] }), [{ picks: [0] }, { picks: [0] }], 'words not ticked are not sent');
  assert.equal(answers({}, { picks: [0] }), null, 'a question with no answer');
  assert.equal(answers({ picks: [0] }, {}), null);
  assert.equal(answers({ picks: [0, 1] }, { picks: [0] }), null, 'two answers to a single choice');
  assert.equal(answers({ useOther: true, other: ' ' }, { picks: [0] }), null, 'ticked with no words');
  assert.equal(answers({ picks: [0] }, { picks: [0], useOther: true, other: '' }), null);
  assert.equal(askAnswers(questions, []), null);
  assert.equal(askAnswers(null, []), null);
});

test('what an answered question or plan says: it is not claimed to have arrived until the session took it, and a phone is named', () => {
  const rec = (more) => ({ kind: 'question', state: 'answered', answered_at: 5, at: 1, taken: true, ...more });
  assert.deepEqual(plain(askOutcome(rec(), t)), { tone: 'ok', say: 'Answered · T5' });
  assert.deepEqual(plain(askOutcome(rec({ by: 'phone' }), t)), { tone: 'ok', say: 'Answered from the phone · T5' });
  assert.deepEqual(plain(askOutcome(rec({ taken: null, by: 'phone' }), t)), { tone: 'open', say: 'Sent from the phone, waiting for the session · T5' });
  assert.deepEqual(plain(askOutcome(rec({ taken: false }), t)), { tone: 'unsure', say: 'The session has not taken this answer: look in the terminal · T5' });
  assert.equal(askOutcome(rec({ state: 'denied' }), t).say, 'Left unanswered · T5');
  assert.equal(askOutcome(rec({ kind: 'plan', state: 'approved' }), t).say, 'Plan approved · T5');
  assert.equal(askOutcome(rec({ kind: 'plan', state: 'denied', by: 'phone' }), t).say, 'Kept in planning from the phone · T5');
  assert.match(askOutcome(rec({ state: 'elsewhere', ended_at: 7, answered_at: null }), t).say, /^Answered in the pane, not here · T7$/);
  assert.equal(askOutcome({ state: 'allowed', answered_at: 5, at: 1, by: 'phone' }, t).say, 'Answered from the phone: Allowed once · T5');
  assert.equal(askOutcome({ state: 'denied', answered_at: 5, at: 1, by: 'computer', taken: null }, t).say, 'Answered: Denied · T5', 'a permission prompt is not watched');
});

test('the Undo line says what is about to happen', () => {
  assert.deepEqual(plain([askDoing('permission', 'allow'), askDoing('permission', 'deny'), askDoing('question', 'answer'), askDoing('question', 'deny'), askDoing('plan', 'approve'), askDoing('plan', 'deny')]),
    ['Allowing', 'Denying', 'Sending your answers', 'Leaving it unanswered', 'Approving the plan', 'Keeping it in planning']);
});

// ------------------------------------------------------------------------------------------------ the page's ask section, run

// Enough of a DOM for the cards: elements in a tree, the selectors the section uses, listeners and focus.
function fakeDom() {
  const focus = { el: null };
  const attr = (el, name) => (name === 'id' ? el.id : name.startsWith('data-') ? el.dataset[name.slice(5).replace(/-(\w)/g, (_, c) => c.toUpperCase())] ?? el.attrs[name] : el.attrs[name]);
  const compound = (el, selector) => (selector.match(/\[[^\]]+\]|[.#]?[\w-]+|:checked/g) || []).every((part) => {
    if (part === ':checked') return el.checked === true;
    if (part[0] === '.') return el.className.split(' ').includes(part.slice(1));
    if (part[0] === '#') return el.id === part.slice(1);
    if (part[0] !== '[') return el.tag === part;
    const [, name, op, value] = part.match(/^\[([\w-]+)(?:(\^?=)["'](.*)["'])?\]$/);
    const held = attr(el, name);
    return held !== undefined && (!op || (op === '=' ? String(held) === value : String(held).startsWith(value)));
  });
  const matches = (el, selector) => selector.split(',').some((one) => {
    const chain = one.trim().split(/\s*>\s*|\s+/);
    if (!compound(el, chain.pop())) return false;
    for (let node = el.parent; chain.length; node = node.parent) {
      if (!node) return false;
      if (compound(node, chain[chain.length - 1])) chain.pop();
    }
    return true;
  });
  const make = (tag) => {
    let text = '';
    const el = { tag, id: '', className: '', value: '', checked: false, disabled: false, attrs: {}, dataset: {}, listeners: {}, children: [], parent: null };
    Object.defineProperty(el, 'textContent', { get: () => text + el.children.map((kid) => kid.textContent).join(''), set: (value) => { el.children = []; text = String(value); } });
    const adopt = (kid) => { kid.remove(); kid.parent = el; return kid; };
    el.classList = { add: (name) => { el.className += ' ' + name; } };
    el.setAttribute = (name, value) => { el.attrs[name] = String(value); };
    el.append = (...kids) => { for (const kid of kids) el.children.push(adopt(kid)); };
    el.prepend = (kid) => { el.children.unshift(adopt(kid)); };
    el.remove = () => { if (el.parent) el.parent.children = el.parent.children.filter((kid) => kid !== el); el.parent = null; };
    el.addEventListener = (type, fn) => { (el.listeners[type] = el.listeners[type] || []).push(fn); };
    el.fire = (type, event = {}) => { for (let node = el; node; node = node.parent) for (const fn of node.listeners[type] || []) fn({ target: el, preventDefault() {}, ...event }); };
    el.querySelectorAll = (selector) => el.children.flatMap((kid) => [...(matches(kid, selector) ? [kid] : []), ...kid.querySelectorAll(selector)]);
    el.querySelector = (selector) => el.querySelectorAll(selector)[0] || null;
    el.closest = (selector) => (matches(el, selector) ? el : el.parent && el.parent.closest(selector));
    el.focus = () => { focus.el = el; };
    el.setSelectionRange = (start, end) => { el.selectionStart = start; el.selectionEnd = end; };
    return el;
  };
  const main = make('main');
  main.id = 'main';
  const empty = make('div');
  empty.className = 'empty';
  main.append(empty);
  return { make, main, focus };
}

const SESSION = 'aaaaaaaa-1111-4111-8111-111111111111';
const COMMAND = 'echo "<img src=x onerror=alert(1)>"';
const ask = (id, kind, tool, input) => ({ id, kind, tool, input, session: SESSION, state: 'open', digest: 'digest-' + id, at: 1, suggestions: ['addRules: Bash'] });
const ASKS = [
  ask('p1', 'permission', 'Bash', { command: COMMAND }),
  ask('q1', 'question', 'AskUserQuestion', QUESTIONS),
  ask('n1', 'plan', 'ExitPlanMode', { plan: '## Steps' }),
];

// The page's ask section with live.js, on the lite page (one short request per look, so nothing waits). `refuse` is answered to the answers first.
async function page(refuse = []) {
  const dom = fakeDom();
  const fetched = [], timers = [];
  let rev = 1;
  const template = prototype('template.html');
  const section = template.slice(template.indexOf('// ---------------------------------------------------------------- permission asks from Claude'), template.indexOf('// The faded message for each send of the session on screen'));
  const sandbox = {
    MODE: 'live', HOSTED: false, drawnFrom: 0, drawnTo: Infinity,
    data: { sessions: [{ id: SESSION, exchanges: [] }], machines: [] }, state: { view: 'reader', session: 0 }, machines: {},
    $: (tag, cls, text) => { const el = dom.make(tag); if (cls) el.className = cls; if (text != null) el.textContent = text; return el; },
    fmtTime: t, renderDock: () => {}, renderMarkdown: (text) => { const el = dom.make('div'); el.textContent = text; return el; },
    location: { protocol: 'http:', hostname: 'localhost' }, window: { addEventListener() {} },
    document: { hidden: false, querySelector: () => ({ content: 'ab'.repeat(32) }), querySelectorAll: (selector) => dom.main.querySelectorAll(selector), getElementById: (id) => (id === 'main' ? dom.main : null), addEventListener() {}, get activeElement() { return dom.focus.el; } },
    fetch: async (url, options) => {
      fetched.push({ url, options });
      const answered = url.endsWith('/permission-answer');
      const { status, body } = (answered && refuse.shift()) || { status: 200, body: answered ? { status: 'ok' } : { status: 'ok', rev, write: true, asks: ASKS } };
      return { ok: status === 200, status, json: async () => body };
    },
    AbortController, setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; }, clearTimeout: () => {}, setInterval: () => 1, clearInterval: () => {},
  };
  const run = vm.runInNewContext([prototype('live.js'), prototype('askcards.js'), prototype('undosend.js'), section, '({ live, permNote });'].join('\n'), sandbox);
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  const look = async () => { rev += 1; run.permNote({ rev }); await settle(); };
  await look();
  const card = (id) => dom.main.querySelector(`.ask-card[data-ask="${id}"]`);
  const button = (id, words) => card(id).querySelectorAll('button').find((el) => el.textContent === words);
  const field = (id, key) => card(id).querySelector(`[data-ask-key="${key}"]`);
  const sent = () => fetched.filter((call) => call.url.endsWith('/permission-answer'));
  // A press, then the end of the Undo window, which alone sends the answer.
  const press = async (id, words) => {
    const before = sent().length;
    button(id, words).fire('click');
    assert.equal(sent().length, before, 'nothing is sent inside the Undo window');
    timers.filter((timer) => timer.ms === ASK_UNDO_SECONDS * 1000).pop().fn();
    await settle();
  };
  return { ...run, dom, fetched, look, card, button, field, sent, press };
}
const bodies = (p) => p.sent().map((call) => JSON.parse(call.options.body));

test('the page says it can show dialogs, and draws each ask with its own buttons and a command as words, never as markup', async () => {
  const p = await page();
  assert.equal(p.fetched[0].options.headers['x-transcript-reader-dialogs'], '1');
  const words = (id) => p.card(id).querySelectorAll('button').map((el) => el.textContent);
  assert.deepEqual(plain([words('p1'), words('q1'), words('n1')]), [['Allow once', 'Deny'], ['Send answers', "Don't answer"], ['Approve, ask me before each edit', 'Keep planning']]);
  assert.equal(p.card('p1').querySelector('pre').textContent, COMMAND);
});

test('an answer is a POST of the ask shown and what was chosen or typed, and nothing that grants more', async () => {
  const p = await page();
  await p.press('p1', 'Allow once');
  await p.press('p1', 'Deny');
  const radio = p.field('q1', '0-1');
  radio.checked = true;
  radio.fire('change');
  const other = p.field('q1', '1-text');
  other.value = 'fuzz';
  other.fire('input');
  await p.press('q1', 'Send answers');
  await p.press('n1', 'Approve, ask me before each edit');
  const note = p.field('n1', 'note');
  note.value = ' Add a test. ';
  note.fire('input');
  await p.press('n1', 'Keep planning');
  assert.deepEqual(bodies(p), [
    { id: 'p1', shown: 'digest-p1', decision: 'allow' },
    { id: 'p1', shown: 'digest-p1', decision: 'deny' },
    { id: 'q1', shown: 'digest-q1', decision: 'answer', answers: [{ picks: [1] }, { picks: [], other: 'fuzz' }] },
    { id: 'n1', shown: 'digest-n1', decision: 'approve' },
    { id: 'n1', shown: 'digest-n1', decision: 'deny', note: 'Add a test.' },
  ]);
  for (const call of p.sent()) assert.deepEqual(plain([call.options.method, call.options.headers['Content-Type']]), ['POST', 'application/json']);
});

test('a redraw of the cards keeps what was typed, and the caret where it was', async () => {
  const p = await page();
  const before = p.field('q1', '0-text');
  before.value = 'DuckDB';
  before.fire('input');
  before.focus();
  before.setSelectionRange(2, 4);
  const note = p.field('n1', 'note');
  note.value = 'Smaller steps.';
  note.fire('input');
  await p.look();
  const after = p.field('q1', '0-text');
  assert.notEqual(after, before, 'the card was drawn again');
  assert.equal(after.value, 'DuckDB');
  assert.equal(p.field('q1', '0-other').checked, true);
  assert.equal(p.field('n1', 'note').value, 'Smaller steps.');
  assert.equal(p.dom.focus.el, after);
  assert.deepEqual([after.selectionStart, after.selectionEnd], [2, 4]);
});

test('an answer refused for the passcode asks for it as an answer, then sends the same answer again', async () => {
  const p = await page([{ status: 401, body: { status: 'error', code: 'step_up_required' } }]);
  const asked = [];
  p.live.setPasscodePrompt(async (answering) => { asked.push(answering); return true; });
  await p.press('p1', 'Allow once');
  assert.deepEqual(asked, [true]);
  assert.deepEqual(bodies(p), [{ id: 'p1', shown: 'digest-p1', decision: 'allow' }, { id: 'p1', shown: 'digest-p1', decision: 'allow' }]);
});
