'use strict';
// The committed expected data of the native reader's parity slices Q5, Q6, Q10 and Q11 is what the page's code answers today. Run from the repo root:
//   node --test tools/page-data-parity.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const astral = (text) => /[\u{10000}-\u{10FFFF}]/u.test(text);

// [script, Swift file, what the data must at least hold so that a script that finds nothing cannot pass]
const DATA = [
  ['find-parity', 'FindParityData', (d) => {
    assert.ok(d.parts.every((p) => p.parts.length >= 3));
    assert.ok(d.searches.filter((s) => s.who !== 'any' && s.scope === 'all').every((s) => s.hits.length > 0), 'every filter finds something');
    assert.ok(d.snippets.some((s) => s.cut.before && s.cut.after));
    assert.ok(d.snippets.some((s) => s.query !== 'catalog' && s.pieces.filter((p) => p.hit).length > 1));
    assert.ok(d.searches.some((s) => s.who === 'failed' && s.query === 'loader' && s.hits.length === 0));
    assert.ok(d.snippets.some((s) => s.cut.before && s.cut.after && s.pieces.some((p) => astral(p.text))), 'a snippet window over characters of two UTF-16 units');
    assert.ok(d.searches.some((s) => astral(s.query) && s.hits.length > 0), 'a query that is long enough only in UTF-16 units');
    const all = (who) => d.searches.find((s) => s.query === 'zeppelin' && s.who === who && s.scope === 'all').hits.map((h) => h.key);
    assert.deepEqual(all('any').filter((k) => k.startsWith('v2:')), ['v2:steps', 'v2:notes', 'v2:reply', 'v2:in'], 'parts of one turn at one time');
    assert.deepEqual(all('needs'), ['v4:reply'], 'an ask with no ask_state is open');
    const part = (key) => d.parts.flatMap((p) => p.parts).find((p) => p.key === key);
    assert.equal(part('v1:reply').folded, false, 'a wake-up that is not folded');
    assert.equal(part('v3:in').text, 'zeppelin with nothing delivered');
    const snippet = (query, key) => d.snippets.find((s) => s.query === query && s.key === key);
    const words = (s) => s.pieces.map((p) => p.text).join('');
    assert.equal(words(snippet('zeppelin', 'v5:in')).length, 160, '50 before and 110 after, with no space to cut at');
    assert.deepEqual(snippet('zeppelin', 'v5:in').pieces.at(-1), { text: 'zepp', hit: true }, 'a match that runs past the window');
    assert.deepEqual(snippet('zeppelin', 'v6:in').cut, { before: false, after: true }, 'a match at the start');
    assert.deepEqual(snippet('zeppelin', 'v7:in').pieces.at(-1), { text: 'zeppelin', hit: true }, 'a match at the end');
    assert.deepEqual(snippet('zep pelin', 'v7:in').pieces.filter((p) => p.hit), [{ text: 'zeppelin', hit: true }], 'marks that touch are one');
    assert.ok(d.folds.some((f) => f.text.startsWith('\u0130') && f.folded.endsWith('prices')), 'capitals beside a letter that lowers to two');
    assert.ok(d.queries.some((q) => q.query.includes('   ') && q.terms.join() === 'real cause'), 'the spaces of a phrase are squeezed');
  }],
  ['wake-parity', 'WakeParityData', (d) => {
    const forms = d.cases.flatMap((c) => c.rows.map((r) => r.form));
    for (const form of ['run', 'row', 'line', 'divider', 'turn']) assert.ok(forms.includes(form), form);
    assert.ok(d.cases.flatMap((c) => c.rows).filter((r) => r.form === 'run').every((r) => r.open.length >= 3 && r.open.every((k) => k.form === 'row')));
    assert.ok(d.cases.flatMap((c) => c.rows).some((r) => r.form === 'divider' && r.card), 'a repeated doorbell with a reply');
    assert.ok(d.cases.some((c) => /from you .* from Firstmate .* from other sessions .* folded .* need you/.test(c.countLine)));
    const asks = d.cases.find((c) => c.name === 'every count of the line');
    assert.deepEqual(asks.turns.filter((t) => t.verdict === 'needs-you').map((t) => t.ask_state), ['open', 'quiet', 'settled', undefined]);
    assert.match(asks.countLine, / 2 need you/, 'only the open ask and the one with no ask_state count');
    const folded = d.cases.flatMap((c) => c.rows).filter((r) => r.form === 'row');
    assert.ok(folded.some((r) => r.opens) && folded.some((r) => !r.opens), 'a row with a reply opens, one without does not');
    assert.ok(d.cases.flatMap((c) => c.rows).some((r) => r.form === 'run' && /^\d\d:\d\d$/.test(r.span)), 'a run that began and ended at one time');
  }],
  ['docfiles-parity', 'DocFilesParityData', (d) => {
    assert.ok(d.groups.length >= 3 && d.taskGroups.length >= 2);
    assert.ok(new Set(d.entries.map((e) => e.at)).size < d.entries.length, 'two files named at one time');
    assert.ok(d.finds.some((f) => f.ids.length === 0) && d.finds.some((f) => f.ids.length > 1));
    assert.ok(d.contents.some((c) => c.list.length >= 4 && c.headings > c.list.length), 'a deeper heading is counted and not listed');
    for (const form of ['above', 'tail', 'where']) assert.ok(d.paths.some((p) => p[form].startsWith('\u2026') && astral(p[form])), `${form} clipped, over characters of two UTF-16 units`);
    assert.ok(d.marks.some((m) => astral(m.text) && m.ranges.length > 1));
    assert.ok(d.findInputs.some((f) => f.run && astral(f.typed)) && d.findInputs.some((f) => f.hint && astral(f.typed) && [...f.typed].length <= 80), 'the letter limit counts UTF-16 units');
    const tied = d.taskGroups.filter((g) => !g.other && d.taskGroups.filter((o) => !o.other && o.at === g.at).length >= 3).map((g) => g.key);
    assert.deepEqual(tied, ['audit-seeds', 'ship-catalog', 'zip-exports'], 'tasks with one newest time go by id');
    assert.ok(d.paths.some((p) => p.icon === 'secret') && d.paths.some((p) => p.icon === 'note'));
    assert.ok(d.folders.some((f) => f.folder) && d.folders.some((f) => !f.folder));
    assert.ok(d.modes.some((m) => m.mode === 'task') && d.modes.some((m) => m.mode === 'folder'));
    for (const key of ['grouping', 'view', 'side', 'expanded']) assert.ok(new Set(d.prefs.map((p) => p[key])).size === 2, key);
    assert.ok(d.sideShows.some((s) => s.shows === 'contents') && d.coloured.some((c) => !c.coloured && astral(c.unit) && c.times <= 262144));
    assert.ok(d.toc.some((s) => s.open) && d.toc.some((s) => s.open === false));
    assert.ok(d.finds.some((f) => f.byTask.length > f.ids.length), 'a word of a task title finds its files by task only');
    assert.ok(d.finds.some((f) => f.query === 'brief' && f.ids.length === 1), 'a name with a capital');
    assert.ok(d.listings.some((l) => l.count === '2 folders, 1 file'), 'one and more than one');
    assert.ok(d.opened.some((o) => o.current && o.open.length > 1), 'the current file is outside the newest group');
    for (const [form, max] of [['above', 40], ['tail', 44], ['where', 30]]) assert.ok(d.paths.some((p) => p[form].length === max && !p[form].startsWith('\u2026')), `${form} just short enough`);
    assert.deepEqual(['~/notes', '~/site/docs'].map((dir) => d.paths.find((p) => p.dir === dir).title), ['notes', 'site/docs']);
    assert.ok(d.pinMatches.some((m) => m.typed === 'OLD' && m.paths.length === 1));
    assert.ok(d.sizes.some((s) => s.text === '100.0 MB'));
    assert.ok(d.parents.some((p) => p.parent === '/') && d.parents.some((p) => p.path && p.parent === ''));
    assert.ok(d.contents.some((c) => new Set(c.list.map((h) => h.indent)).size === 3), 'three depths');
  }],
  ['permission-parity', 'PermissionParityData', (d) => {
    const cards = d.cases.map((c) => c.card);
    for (const kind of ['allow', 'deny', 'undo']) assert.ok(cards.some((c) => c.buttons.some((b) => b.kind === kind)), kind);
    assert.ok(cards.some((c) => c.buttons.some((b) => !b.enabled)), 'a button another card holds off');
    assert.ok(cards.some((c) => c.away) && cards.some((c) => c.problem) && cards.some((c) => c.note) && cards.some((c) => c.chip) && cards.some((c) => c.where === null));
    for (const state of ['open', 'allowed', 'denied', 'elsewhere', 'expired', 'gone']) assert.ok(d.cases.some((c) => JSON.parse(c.record).state === state), state);
    const fields = cards.flatMap((c) => c.fields);
    assert.ok(fields.some((f) => f.block && f.text.includes('\n')) && fields.some((f) => !f.block && f.code) && fields.some((f) => !f.block && !f.code));
    assert.equal(d.undoSeconds, 3, 'the native reader holds an answer as long as the page does');
    assert.ok(d.places.some((p) => p.place === -1) && d.places.some((p) => p.place > 1));
    assert.ok(d.orders.some((o) => o.order.length > 2) && d.blocked.some((b) => b.open) && d.blocked.some((b) => !b.open));
  }],
];

for (const [script, name, holds] of DATA) {
  const { build, generate } = require(`./${script}`);
  const file = path.join(root, 'Tests/ConnReaderTests', `${name}.swift`);
  test(`${name}.swift is what the page answers`, () => {
    assert.ok(fs.readFileSync(file, 'utf8') === generate(root), `${name}.swift is out of date: node tools/${script}.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/${name}.swift`);
  });
  test(`${name} holds what a port must be held to`, () => holds(build(root)));
  test(`${name}.swift keeps its raw string whole`, () => {
    const json = fs.readFileSync(file, 'utf8').split('#"""\n')[1].split('\n"""#\n')[0];
    assert.ok(!json.includes('#') && !json.includes('\n'));
    JSON.parse(json, (_, value) => { assert.ok(typeof value !== 'string' || !/\p{Surrogate}/u.test(value), 'half a character, which Swift cannot read'); return value; });
    assert.deepEqual(JSON.parse(json), build(root));
  });
}
