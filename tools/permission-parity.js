'use strict';
// Runs the page's own permission card (prototype/askcards.js, machines.js and the page's askCard) over made-up asks and prints the Swift file that holds what
// the page answers: node tools/permission-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/PermissionParityData.swift
const vm = require('vm');
const data = require('./page-data');

// What askCard reads from the page around it, and an element that only remembers what it was given. The page draws times in the reader's own zone; here and in
// the Swift test they are UTC, so the file is the same on every machine.
const PRELUDE = `
const RealIntl = globalThis.Intl;
const Intl = { DateTimeFormat: function (locale, options) { return new RealIntl.DateTimeFormat(locale, { ...options, timeZone: 'UTC' }); } };
const fmtTime = s => new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(new Date(s * 1000));
const $ = (tag, cls, text) => ({ tag, cls: cls || '', textContent: text == null ? '' : String(text), kids: [], dataset: {},
  append(...nodes) { this.kids.push(...nodes); }, prepend(...nodes) { this.kids.unshift(...nodes); }, setAttribute() {}, addEventListener() {} });
let data = { machines: [] }, perm = { write: true, errors: new Map(), sending: new Set() }, held = null;
const askHold = { meta: () => held, left: () => held.left, active: () => Boolean(held) };
const answerAsk = () => {}, undoAsk = () => {};
`;
const RUN = `
;({
  card: (record, context) => {
    data = { machines: context.machines || [] };
    perm = { write: context.write !== false, errors: new Map(context.problem ? [[record.id, context.problem]] : []), sending: new Set(context.sending || []) };
    held = context.held || null;
    return askCard(record);
  },
  place: askPlace, of: asksOf, blocked: askBlockedReason, undoSeconds: ASK_UNDO_SECONDS,
});
`;

function page(root) {
  const template = data.read(root, 'template.html');
  const code = [PRELUDE, data.read(root, 'askcards.js'), data.read(root, 'machines.js'), data.between(template, '  function askCard(rec) {', '  // Draws the open ask(s)'), RUN].join('\n');
  return vm.runInNewContext(code, {});
}

const has = (node, cls) => node.cls.split(' ').includes(cls);
const find = (node, cls) => node.kids.find((kid) => has(kid, cls));

// The page's card as the values a person reads.
function shown(node) {
  const head = find(node, 'ask-head');
  const chip = find(head, 'mchip');
  const foot = find(node, 'ask-foot');
  const where = find(node, 'ask-where');
  const note = find(node, 'ask-note');
  const say = find(foot, 'ask-say');
  return {
    settled: has(node, 'settled'),
    away: has(node, 'away'),
    tag: find(head, 'ask-tag').textContent,
    title: head.kids.find((kid) => kid.tag === 'b').textContent,
    time: find(head, 'ask-time').textContent,
    chip: chip ? { label: chip.textContent, help: chip.title } : null,
    where: where ? where.textContent : null,
    fields: find(node, 'ask-body').kids.map((row) => {
      const [key, value] = row.kids;
      const block = has(row, 'block');
      return { key: key.textContent, text: value.textContent, block, code: block || has(value, 'mono') };
    }),
    buttons: foot.kids.filter((kid) => kid.tag === 'button').map((b) => ({ kind: b.cls.split(' ')[1], label: b.textContent, help: b.title, enabled: !b.disabled })),
    say: say ? say.textContent : '',
    problem: Boolean(say && has(say, 'problem')),
    note: note ? note.textContent : null,
  };
}

const T = Date.UTC(2026, 10, 30, 8, 4) / 1000;
const ask = (tool, input, extra = {}) => ({ id: 'p0a1b2c3d4e5f', session: 'aaaa1111', tool, input, cwd: '/work/catalog', mode: 'default', at: T, state: 'open', digest: 'digest-of-it', answered_at: null, ended_at: null, suggestions: [], ...extra });
const BASH = { command: 'rm -rf build && make', description: 'Clean and rebuild' };
const ME = 'p0a1b2c3d4e5f';
const OTHER = 'p9z9z9z9z9z9z';
const FAR = (extra = {}) => ask('Bash', BASH, { machine: 'bravo', ...extra });
const BRAVO = (status, extra = {}) => ({ machines: [{ id: 'bravo', label: 'Bravo Mac', status, ...extra }] });

const TOOLS = ['Write', 'Edit', 'MultiEdit', 'NotebookEdit', 'Read', 'Glob', 'Grep', 'WebFetch', 'WebSearch', 'Task', 'Agent', 'SomethingNew', '', 'mcp__tracker__create_issue', 'mcp__a__b__c', 'mcp__x', 'mcp____y'];

const CASES = [
  ['a command with what it is for', ask('Bash', BASH)],
  ['the known keys first, the rest in the order they came', ask('Edit', { replace_all: false, file_path: 'src/loader.py', zeta: 1, new_string: 'a = 2', old_string: 'a = 1' })],
  ['a text of several lines', ask('Write', { content: 'one\ntwo\n', file_path: 'notes.txt' })],
  ['one line over a hundred, one of a hundred', ask('Grep', { path: 'p'.repeat(100), pattern: 'x'.repeat(101) })],
  ['what is not a string', ask('mcp__tracker__create_issue', { labels: ['a', 'b'], empty: [], none: {}, count: 1.5, flag: true, nothing: null, deep: { list: [{ k: 'v "w" \\ #1' }] } })],
  ['characters of two UTF-16 units', ask('Bash', { command: 'echo "quoted" \\ back', other: '\u{1F680}'.repeat(51), short: '\u{1F680}'.repeat(50) })],
  ['no input at all', ask('Read', {})],
  ...TOOLS.map((tool) => [`the title of ${tool || 'no tool'}`, ask(tool, { a: 'b' })]),
  ['what Claude also offers', ask('Bash', BASH, { suggestions: ['allow make in this folder', 'accept edits'] })],
  ['no folder', ask('Bash', BASH, { cwd: '' })],
  ['allow held', ask('Bash', BASH), { held: { id: ME, decision: 'allow', left: 3 } }],
  ['deny held', ask('Bash', BASH), { held: { id: ME, decision: 'deny', left: 1 } }],
  ['another card is held', ask('Bash', BASH), { held: { id: OTHER, decision: 'allow', left: 2 } }],
  ['the answer is out', ask('Bash', BASH), { sending: [ME] }],
  ['another answer is out', ask('Bash', BASH), { sending: [OTHER] }],
  ['an answer that was refused', ask('Bash', BASH), { problem: 'Not answered: The agent moved on.' }],
  ['a page that cannot write', ask('Bash', BASH), { write: false }],
  ['another machine', FAR(), BRAVO('up')],
  ['another machine, part of it not shown', FAR({ partial: true }), BRAVO('up')],
  ['another machine that does not answer', FAR(), BRAVO('down', { since: T - 600 })],
  ['another machine never seen to stop', FAR(), BRAVO('down')],
  ['another machine to update', FAR(), BRAVO('needs_update')],
  ['a machine the list does not name', FAR(), { machines: [] }],
  ['allowed', ask('Bash', BASH, { state: 'allowed', answered_at: T + 120 })],
  ['denied', ask('Bash', BASH, { state: 'denied', answered_at: T + 180 })],
  ['answered in the pane', ask('Bash', BASH, { state: 'elsewhere', ended_at: T + 60, suggestions: ['accept edits'] })],
  ['expired', ask('Bash', BASH, { state: 'expired', ended_at: T + 600 })],
  ['ended by a restart', ask('Bash', BASH, { state: 'gone', ended_at: T + 240 })],
  ['a record with no end time', ask('Bash', BASH, { state: 'gone' })],
  ['a record of another machine', FAR({ state: 'allowed', answered_at: T + 120 }), BRAVO('up')],
  ['a record where the page cannot write', ask('Bash', BASH, { state: 'allowed', answered_at: T + 120 }), { write: false }],
];

const TURNS = [100, null, 200, 0, 300];
const PLACES = [50, 100, 150, 200, 250, 300, 999];
const ASKS = [{ id: 'p2', session: 's1', at: 5 }, { id: 'p1', session: 's1', at: 5 }, { id: 'p0', session: 's2', at: 3 }, { id: 'p3', session: 'other', at: 1 }, { id: 'p4', session: 's2', at: 9 }];
const IDS = [['s1', 's2'], ['s2'], []];

function build(root) {
  const it = page(root);
  return data.plain({
    undoSeconds: it.undoSeconds,
    cases: CASES.map(([name, record, context = {}]) => ({ name, record: JSON.stringify(record), context, card: shown(it.card(record, context)) })),
    places: PLACES.map((at) => ({ turns: TURNS, at, place: it.place(TURNS.map((t) => ({ at: t })), at) })),
    orders: IDS.map((ids) => ({ asks: ASKS, ids, order: it.of(ASKS, ids).map((a) => a.id) })),
    blocked: [true, false].map((open) => ({ label: 'Atlas', open, say: it.blocked('Atlas', open) })),
  });
}

const generate = (root) => data.swiftFile('PermissionParityData', [
  'What the page answers for made-up permission asks (the card, where it goes, the order, the words of a blocked Send). Written by tools/permission-parity.js:',
  'node tools/permission-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/PermissionParityData.swift',
  'tools/page-data-parity.test.js fails when this file is not what the page answers today.',
], build(root));

module.exports = { build, generate };

if (require.main === module) process.stdout.write(generate(process.argv[2] || process.cwd()));
