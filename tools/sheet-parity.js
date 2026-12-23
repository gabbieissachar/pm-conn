'use strict';
// Runs the answer sheet page's own rules (prototype/questionnaire.html, the block between "rules:start" and "rules:end", and its `clean` and `fields`
// lines) over the frozen fixtures in setup/transcript-reader/answer-sheet-fixtures/ and prints what the page would type for a set of picks, as JSON.
// The native sheet's SheetRulesTests holds this output, compacted, in Tests/ConnReaderTests/SheetParityData.swift as its expected lines. Regenerate
// that file when a fixture or the page's rules change:  node tools/sheet-parity.js "$(git rev-parse --show-toplevel)"
// It also runs the page's own `pointer` (prototype/live.js, with its `clip`) on the replies of `POINTERS` below, in UTC and on a fixed "today", so the start of the line
// (the pointer to the reply that asked) is held to the page's code too. It reads three files and writes nothing.
process.env.TZ = 'UTC';
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const root = process.argv[2];
const HTML = fs.readFileSync(path.join(root, 'setup/transcript-reader/prototype/questionnaire.html'), 'utf8');
const rules = HTML.slice(HTML.indexOf('/* rules:start'), HTML.indexOf('/* rules:end */'));
const cleanLine = HTML.split('\n').find((l) => l.trim().startsWith('const clean = '));
const fieldsLine = HTML.split('\n').find((l) => l.trim().startsWith('const fields = '));
if (!cleanLine || !fieldsLine) throw new Error('the page changed: clean or fields not found');
const sandbox = vm.runInNewContext(
  `${cleanLine}\n${fieldsLine}\n${rules}\n({ clean, settledKeys, isAnswered, openCards, answerLine, messageOf, fillPlan, leftOut, countText, listKeys })`,
  { Boolean, URLSearchParams, String });

const dir = path.join(root, 'setup/transcript-reader/answer-sheet-fixtures');
const POINTER = 'Re your reply at 09:14 ("Review"): ';
const out = {};
for (const file of fs.readdirSync(dir).filter((f) => f.endsWith('.expect.json')).sort()) {
  const e = JSON.parse(fs.readFileSync(path.join(dir, file), 'utf8'));
  if (!e.sheet) continue;
  const q = {
    cards: e.cards.map((c) => ({ key: c.key, question: c.question, depends: c.depends || '', recommended: c.recommended, options: c.options.map(([value, note, recommended]) => ({ value, note, recommended })) })),
    corrections: [], resolved: e.resolved || [], locked: e.locked || [], left_out: e.left_out || [], sent: {},
  };
  const first = {}; q.cards.forEach((c) => { if (c.options.length) first[c.key] = c.options[0].value; });
  const filled = {}; sandbox.fillPlan(q, {}, false).forEach((f) => { filled[f.key] = f.value; });
  const custom = {};
  q.cards.forEach((c, i) => { if (i === 0) custom[c.key] = sandbox.clean('first;\nsecond  third\r\n'); if (i === 1) custom[c.key] = sandbox.clean('k=v; w'); if (i === 2) custom[c.key] = c.options.length ? c.options[c.options.length - 1].value : 'x'; });
  const lastOnly = {}; const lastCard = q.cards[q.cards.length - 1]; lastOnly[lastCard.key] = lastCard.options.length ? lastCard.options[0].value : 'x';
  const withSent = (sent) => ({ ...q, sent, sent_at: 1 });
  const firstSent = { [q.cards[0].key]: 'done' };
  const allSent = {}; q.cards.forEach((c) => { allSent[c.key] = 'done'; });
  const scenario = (name, qq, picks, reopened) => ({
    name, picks, reopened, sent: qq.sent,
    line: sandbox.messageOf(qq, picks, POINTER, reopened),
    count: sandbox.countText(qq, picks, reopened),
    leftOut: sandbox.leftOut(qq, picks, reopened),
    fill: sandbox.fillPlan(qq, picks, reopened).map((f) => `${f.key}=${f.value}`),
    open: sandbox.openCards(qq, reopened).map((c) => c.key),
    answered: sandbox.isAnswered(qq, reopened),
  });
  out[file.replace('.expect.json', '')] = [
    scenario('nothing', q, {}, false),
    scenario('first', q, first, false),
    scenario('filled', q, filled, false),
    scenario('custom', q, custom, false),
    scenario('last-only', q, lastOnly, false),
    scenario('first-sent', withSent(firstSent), first, false),
    scenario('all-sent', withSent(allSent), first, false),
    scenario('all-sent-reopened', withSent(allSent), first, true),
  ];
}

// The page's pointer, with a clock that stands still.
const NOW = 1796000000 + 3 * 3600;
const live = fs.readFileSync(path.join(root, 'setup/transcript-reader/prototype/live.js'), 'utf8');
const clipLine = live.split('\n').find((l) => l.trim().startsWith('const clip = '));
const from = live.indexOf('    function pointer(at, reply, passage, unheld = false, asks = []) {');
const to = live.indexOf('\n    }\n', from) + 6;
if (!clipLine || from < 0 || to < from) throw new Error('the page changed: clip or pointer not found');
class FixedDate extends Date { constructor(...a) { if (a.length === 0) super(NOW * 1000); else super(...a); } static now() { return NOW * 1000; } }
const page = vm.runInNewContext(`${clipLine}\n${live.slice(from, to)}\n({ pointer })`, { Intl, Date: FixedDate });
const POINTERS = [
  ['plain, today', NOW - 120, '## Review group B\n\nBody.', false, []],
  ['another day', NOW - 3 * 86400, '## Review group B\n\nBody.', false, []],
  ['no time', 0, 'A reply with no time.', false, []],
  ['markdown in the opening words', NOW - 60, '- **Bold** item with `code` and _under_score\n\nrest', false, []],
  ['list markers and a first blank line', NOW - 60, '\n\n1) First thing\n2) Second', false, []],
  ['a long opening is cut', NOW - 60, 'This opening is much longer than sixty characters and goes on and on until it is cut short by the clip.', false, []],
  ['characters that could run in a shell', NOW - 60, 'Costs $5 and `x` and a back\\slash done', false, []],
  ['tabs and runs of spaces', NOW - 60, 'Words\t\twith   gaps', false, []],
  ['from before a clear, with the questions', NOW - 60, '## Review\n\nBody.', true, ['A1: Which month', 'A2: Who *gets* it', 'A3: How `many`']],
  ['from before a compaction, no questions', NOW - 60, '# Heading\n\n| a | b |\n| - | - |\n> quoted *text* here with _marks_', true, []],
  ['questions that are cut at 400', NOW - 60, 'x', true, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map((n) => `K${n}: ${'a question that is long '.repeat(4)}${n}`)],
  ['a reply that is cut at 300', NOW - 60, 'word '.repeat(80), true, []],
];
const pointers = POINTERS.map(([name, at, reply, unheld, asks]) => ({ name, at, reply, unheld, asks, now: NOW, text: page.pointer(at, reply, '', unheld, asks) }));
console.log(JSON.stringify({ fixtures: out, pointers }, null, 1));
