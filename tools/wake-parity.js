'use strict';
// Runs the page's own wake-up rows (the code of prototype/template.html that draws them, over a small stand-in for the document) on made-up turns and prints the
// Swift file that holds what it drew: node tools/wake-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/WakeParityData.swift
const vm = require('vm');
const data = require('./page-data');

// The page writes its dates in the browser's language, and that language's words change with the version of the machine's locale data. The data here is made with a
// fixed writing instead, the same on every machine: "Mon 30 Nov", "30 Nov", "09:10", in UTC. A Swift test formats with the same.
const DATES = { timeZone: 'UTC', day: 'EEE d MMM', shortDay: 'd MMM', time: 'HH:mm' };
const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
function DateTimeFormat(_, options) {
  const two = (n) => String(n).padStart(2, '0');
  return { format(date) {
    if (options.hour) return `${two(date.getUTCHours())}:${two(date.getUTCMinutes())}`;
    const day = `${date.getUTCDate()} ${MONTHS[date.getUTCMonth()]}`;
    return options.weekday ? `${DAYS[date.getUTCDay()]} ${day}` : day;
  } };
}
const at = (day, hour, minute) => Date.UTC(2026, 10, day, hour, minute) / 1000;
const wake = (label, when, extra = {}) => ({ source: 'wake', label, at: when, reply_at: when, reply: '', reply_words: 0, tools: 0, folded: true, ...extra });
// A wake-up's reply ends a minute after it rang: a run ends at its last reply, not at its last ring.
const said = (label, when, extra = {}) => wake(label, when, { reply: 'Nothing new.', reply_words: 2, reply_at: when + 60, ...extra });
const captain = (when) => ({ source: 'captain', label: 'You', at: when, reply: 'Done.' });
const rang = (when, extra = {}) => ({ source: 'firstmate', label: 'Firstmate', at: when, repeat: true, ...extra });
const from = (source, when, extra = {}) => ({ source, label: source, at: when, reply: 'Done.', ...extra });
const cleared = (when) => ({ source: 'session', label: 'Session aaaa0000, cleared later', at: when });
const several = (n, day, hour) => Array.from({ length: n }, (_, i) => said(`heartbeat ${i + 1}`, at(day, hour, i * 7)));

const CASES = [
  { name: 'one', turns: [said('heartbeat', at(30, 9, 10))] },
  { name: 'two stay rows', turns: several(2, 30, 9) },
  { name: 'three become one', turns: several(3, 30, 9) },
  { name: 'ten', turns: several(10, 30, 9) },
  { name: 'split by a message', turns: [...several(3, 30, 9), captain(at(30, 10, 0)), ...several(2, 30, 11)] },
  { name: 'split by a wake-up that added something', turns: [...several(3, 30, 9), wake('signal: build done', at(30, 10, 0), { folded: false, reply: 'The build is done.', reply_words: 4 }), ...several(3, 30, 11)] },
  { name: 'split by a divider', turns: [...several(3, 30, 9), rang(at(30, 9, 30)), cleared(at(30, 9, 40)), ...several(3, 30, 10)] },
  { name: 'a repeated doorbell that was answered', turns: [from('firstmate', at(30, 9, 0)), rang(at(30, 9, 5), { reply: 'Read it.', reply_words: 2 })] },
  { name: 'every count of the line', turns: [captain(at(30, 9, 0)), from('firstmate', at(30, 9, 1)), from('peer', at(30, 9, 2), { verdict: 'needs-you', ask_state: 'open' }), said('a', at(30, 9, 3)),
    ...['quiet', 'settled', undefined].map((ask_state, i) => from('peer', at(30, 9, 4 + i), { verdict: 'needs-you', ask_state }))] },
  { name: 'over midnight', turns: [said('a', at(29, 23, 50)), said('b', at(29, 23, 58)), said('c', at(30, 0, 5))] },
  { name: 'one minute', turns: [wake('a', at(30, 9, 0)), wake('b', at(30, 9, 0)), wake('c', at(30, 9, 0))] },
  { name: 'no time', turns: [wake('a', null), wake('b', null), wake('c', null)] },
  { name: 'no reply and a long label', turns: [wake('a command whose label 🚀\nruns to two lines', at(30, 9, 0))] },
  { name: 'shown', showWakes: true, turns: [...several(3, 30, 9), wake('tools only', at(30, 9, 40), { tools: 2 }), wake('quiet', at(30, 9, 50))] },
];

// The stand-in: only what the drawing code asks of an element.
function element(tag, cls, text) {
  const node = {
    tag, cls: cls || '', textContent: text === undefined || text === null ? '' : String(text), title: '', id: '', dataset: {}, attributes: {}, children: [], events: {},
    append(...kids) { for (const k of kids) node.children.push(...(k.tag === 'fragment' ? k.children : [k])); },
    replaceChildren(...kids) { node.children = []; node.append(...kids); },
    setAttribute(name, value) { node.attributes[name] = String(value); },
    getAttribute(name) { return name in node.attributes ? node.attributes[name] : null; },
    addEventListener(name, fn) { node.events[name] = fn; },
  };
  return node;
}

function page(root) {
  const html = data.read(root, 'template.html');
  const loop = data.between(html, '    let run = null, runCount = 0, taskRun = null, taskCount = 0;', '    if (endAt < exs.length)');
  const repeated = data.between(html, '    if (ex.source === "firstmate" && ex.repeat) {', 'return line;\n    }', { through: true });
  const code = `
    ${['const fmtTime = ', 'const fmtDay = ', 'const fmtShortDay = ', 'const fmtWhen = '].map((s) => data.line(html, s)).join('\n')}
    ${data.between(html, '  function summaryLine(', '  function copySelectionToggle(')}
    ${data.between(html, '  function runSpan(', '  function jump(')}
    ${data.between(html, '  function exchangeNode(', '  // Named as in Herdr')}
    function inputBlock(ex, index) {
      ${repeated}
      const block = $("div", "input"); block.id = "ex-" + index; return block;
    }
    ${data.read(root, 'asks.js')}
    ({ countLine(exs) {
      ${data.between(html, '    const count = p => exs.filter(p).length;', '    const pane = session && session.pane;')}
      return summary.textContent;
    }, draw(exs, showWakes) {
      const state = { showWakes, open: new Set() }, main = $("main"), sid = "c", startAt = 0, endAt = exs.length, taskShows = () => true, collapseTaskRun = () => {};
      globalThis.state = state;
      ${loop}
      return main;
    } });`;
  const sandbox = {
    $: element, document: { createDocumentFragment: () => element('fragment') }, reveals: new Map(), replyCard: () => element('div', 'reply'), appBlock: () => null, addTaskChip: () => {},
    Intl: { DateTimeFormat },
  };
  return vm.runInNewContext(code, sandbox);
}

// One turn as the page drew it.
function drawn(node, turns) {
  if (node.cls === 'divider') {
    const index = node.id ? Number(node.id.slice(3)) : turns.findIndex((t) => t.source === 'session' && node.textContent.startsWith(t.label));
    return { form: 'divider', turn: index, words: node.textContent, ...(node.title ? { tooltip: node.title } : {}) };
  }
  const index = Number(node.id.slice(3));
  if (turns[index].source !== 'wake') return { form: 'turn', turn: index };
  const [first] = node.children;
  if (first.cls === 'fold') {
    first.events.click();
    return { form: 'row', turn: index, time: first.children[0].textContent, words: first.children[1].textContent, count: first.children[2].textContent, opens: node.children[1].children.length > 0 };
  }
  return { form: 'line', turn: index, words: first.textContent, tooltip: first.title, card: node.children.length > 1 };
}

function build(root) {
  const { draw, countLine } = page(root);
  return data.plain({
    dates: DATES,
    cases: CASES.map(({ name, turns, showWakes = false }) => {
      const main = draw(turns, showWakes);
      // A run of three or more is one button until it is pressed: the page's own press then gives its turns.
      // A reply card is a second element after its message (or after the line a repeated doorbell draws): it is said on that row, `card`.
      const pieces = [];
      for (const child of main.children) {
        if (child.cls !== 'reply') pieces.push({ child });
        else pieces[pieces.length - 1].card = true;
      }
      const rows = pieces.flatMap(({ child, card }) => {
        if (child.cls !== 'foldrun') return [{ ...drawn(child, turns), ...(card ? { card } : {}) }];
        const [toggle] = child.children;
        if (child.children.length !== 1 || toggle.tag !== 'button' || toggle.id || toggle.cls !== 'fold') return child.children.map((k) => drawn(k, turns));
        const row = { form: 'run', key: child.dataset.key, span: toggle.children[0].textContent, words: toggle.children[1].textContent };
        toggle.events.click();
        return [{ ...row, open: child.children.map((k) => drawn(k, turns)) }];
      });
      return { name, showWakes, turns, rows, countLine: countLine(turns) };
    }),
  });
}

const generate = (root) => data.swiftFile('WakeParityData', [
  'Expected data for the native reader\'s wake-up rows and dividers (parity slice Q6): what the page\'s own code in `prototype/template.html` draws for made-up turns,',
  'closed (`rows`) and, for a run, opened (`open`). `turn` is an index into `turns`; `card` says a reply card follows, `opens` that a press on the row shows one. Dates are written as `dates` says (the page uses the browser\'s).',
  'Generated, do not edit: node tools/wake-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/WakeParityData.swift . Every word is invented.',
], build(root));

module.exports = { build, generate };
if (require.main === module) process.stdout.write(generate(process.argv[2]));
