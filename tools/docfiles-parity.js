'use strict';
// Runs the page's own Documents tab rules (prototype/docfiles.js, and the contents list made from prototype/markdown.js's headings) over made-up files and prints the
// Swift file that holds the answers: node tools/docfiles-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/DocFilesParityData.swift
const vm = require('vm');
const data = require('./page-data');

const at = (minute) => Date.UTC(2026, 10, 30, 8, minute) / 1000;
const HOME = '~/homes/alpha';
const DOCS = {
  a1: { name: 'plan.md', dir: `${HOME}/data/ship-catalog` }, a2: { name: 'report.md', dir: `${HOME}/data/ship-catalog` }, a3: { name: 'Brief.md', dir: `${HOME}/data/ship-catalog/context` },
  b1: { name: 'shot.png', dir: `${HOME}/data/scout-plants/assets`, kind: 'image' }, c1: { name: 'import_catalog.py', dir: '~/.treehouse/alpha/3/repo/src', kind: 'code' },
  c2: { name: 'loader.py', dir: '~/.treehouse/alpha/3/repo/src', kind: 'code' }, d1: { name: 'page.html', dir: '~/workspace/site/docs', kind: 'html' }, e1: { name: 'notes.txt', dir: '/tmp/scratch', kind: 'text' },
  f1: { name: 'keys.bin', dir: '~', kind: 'note', why: 'binary' }, f2: { name: 'private.txt', dir: '~', kind: 'note', why: 'secret' },
  g1: { name: 'stock.md', dir: `${HOME}/data/audit-seeds` }, g2: { name: 'export.md', dir: `${HOME}/data/zip-exports` },
  h1: { name: '🚀 launch.md', dir: '~/workspace/customers/north-region/quarterly-planning/final-🚀-copies/october' },
};
// Some are named at one time (two in a folder, two in different folders): the later entry then comes first. Three tasks share a newest time: their ids then decide.
const MINUTES = { a1: 5, a2: 5, a3: 9, b1: 12, c1: 3, c2: 20, d1: 12, e1: 1, f1: 7, f2: 2, g1: 9, g2: 9, h1: 4 };
const ENTRIES = Object.keys(DOCS).map((id, index) => ({ id, at: at(MINUTES[id]), index }));
const LEADER = { dir: HOME, tasks: { 'ship-catalog': { title: 'Ship the catalog import', state: 'In flight', more: 2 }, 'scout-plants': {} } };
const LISTINGS = [
  { path: '/home/demo/workspace/site', shown: '~/workspace/site', parent: '/home/demo/workspace', parent_name: 'workspace', entries: [{ name: 'docs', kind: 'dir' }, { name: 'page.html', kind: 'html', size: 2048, mtime: 10 }, { name: 'README.md', kind: 'md', size: 12, mtime: 9 }] },
  { path: '/home/demo', shown: '~', parent: null, entries: [{ name: 'workspace', kind: 'dir' }], truncated: true },
  { path: '/', shown: '/', entries: [] },
  { path: '/home/demo/plans', shown: '~/plans', parent: '/home/demo', parent_name: 'demo', entries: [{ name: 'new', kind: 'dir' }, { name: 'old', kind: 'dir' }, { name: 'plan.md', kind: 'md', size: 12, mtime: 8 }] },
];
const ANSWERS = [
  { results: [{ path: '/home/demo/workspace/site/docs', name: 'docs', kind: 'dir' }, { path: '/home/demo/workspace/site/docs/page.html', name: 'page.html', kind: 'html', where: 'docs' }], truncated: false },
  { results: [{ path: '/plan.md', name: 'plan.md', kind: 'md' }], truncated: true, partial: true },
  { results: [] },
];
const PINS = [{ path: '/home/demo/workspace/site', name: 'site', shown: '~/workspace/site' }, { path: '/home/demo/old', name: 'Old site', state: 'gone' }, { path: '/home/demo/shut', name: 'shut', state: 'blocked' }];
const SIZES = [0, 1, 1023, 1024, 1536, 1048575, 1048576, 5347738, 104857600];
// Folders no made-up file is in: a bland name with and without a parent to keep, and paths just at and just over each clip length.
const EDGE_DIRS = ['~/notes', '~/site/docs', ...[28, 29, 42, 43].map((n) => `~/${'a'.repeat(n)}`), ...[38, 39].map((n) => `~/${'b'.repeat(n)}/end`)];
const PARENTS = ['/home/demo/workspace', '/home/demo/', '/home', '/', 'plan.md', ''];
const FOLDER_OF = [{ path: '/home/demo/workspace/site/page.html' }, { path: '/page.html' }, { path: 'site/page.html' }, {}];
const STORED = [null, 'task', 'folder', 'files', 'groups', 'contents', '1', '0'];
const SESSIONS = [{ leader: { dir: HOME } }, { leader: { dir: '' } }, {}];
// A source too big to hold here is <unit> written <times> over.
const COLOURED = [['x', 1, 'python'], ['x', 1, ''], ['x', 262144, 'python'], ['x', 262145, 'python'], ['🚀', 131072, 'python'], ['🚀', 131073, 'python']];
const TOC = [['opened', 'a', false], ['set', 'a', true], ['opened', 'a', false], ['set', 'b', false], ['opened', 'a', false], ['opened', 'b', false], ['opened', 'b', true], ['opened', 'b', false]];
const SOURCES = ['', 'one', 'one\n', 'one\ntwo', 'one\r\ntwo\rthree\n', '\n'];
const PAGES = [
  { name: 'three levels and a deeper one', text: '---\ntitle: x\n---\n# Plan\n\nIntro.\n\n## Goal with `code` and **bold**\n\n### Steps\n\n#### Deeper, not listed\n\n##### Deepest\n\n## Risks\n' },
  { name: 'starts at level three', text: '### First\n\ntext\n\n##### Third below\n\n###### Too deep\n\n# Higher later\n' },
  { name: 'a heading inside a fence is none', text: '# Real\n\n```\n# not a heading\n```\n' },
  { name: 'none', text: 'Just words.\n' },
];

function build(root) {
  const html = data.read(root, 'template.html');
  const docfiles = vm.runInNewContext(`${data.read(root, 'docfiles.js')}\ndocfiles;`, {});
  const sandbox = {};
  vm.createContext(sandbox);
  for (const name of ['vendor/markdown-it.min.js', 'markdown.js']) vm.runInContext(data.read(root, name), sandbox);
  const markdown = vm.runInContext('markdownView;', sandbox);
  const kinds = vm.runInNewContext(`${data.line(html, 'const DOC_KINDS = ')}\nDOC_KINDS;`, {});
  // The page's contents list keeps the three highest levels a file uses. The three lines are the page's; a change to any is said.
  const top = data.line(html, 'const minLevel = Math.min(').trim();
  const kept = data.line(html, 'md.headings.filter(h => h.level <= ').trim();
  const link = data.line(html, 'const a = $("a", "toc-l"').trim();
  const contents = (headings) => vm.runInNewContext(`${top}\nconst out = [];\n${kept} ${link} out.push({ indent: Number(a.cls.slice('toc-l'.length)), text: a.text }); });\nout;`,
    { md: { headings: headings.map((h) => ({ ...h, el: {} })) }, Math, $: (tag, cls, text) => ({ cls, text }) });

  const tocKeep = docfiles.tocKeeper();
  const names = (list) => list.map((e) => e.id);
  const group = (g) => ({ ...g, files: names(g.files) });
  const QUERIES = [['', 'all'], ['catalog', 'all'], ['CATALOG ship', 'all'], ['py src', 'all'], ['', 'code'], ['load', 'code'], ['nothing', 'all'], ['import', 'all'], ['brief', 'all']];
  return data.plain({
    docs: DOCS, entries: ENTRIES, leader: LEADER, kinds,
    paths: [...Object.values(DOCS), ...EDGE_DIRS.map((dir) => ({ dir }))].map((d) => ({ dir: d.dir, title: docfiles.title(d.dir), above: docfiles.above(d.dir), tail: docfiles.tail(d.dir), task: docfiles.taskOf(d.dir, LEADER), inside: docfiles.inside(d.dir, LEADER), where: docfiles.where(d, LEADER), icon: docfiles.iconKind(d) })),
    groups: docfiles.groups(ENTRIES, DOCS).map(group),
    taskGroups: docfiles.taskGroups(ENTRIES, DOCS, LEADER).map(group),
    opened: [true, false].flatMap((wide) => [null, 'c2', 'a2'].map((current) => ({ wide, current, open: [...docfiles.opened(docfiles.groups(ENTRIES, DOCS), current, wide)] }))),
    counts: docfiles.counts(ENTRIES, DOCS),
    finds: QUERIES.map(([query, kind]) => ({ query, kind, narrowing: docfiles.narrowing(query, kind), ids: names(docfiles.find(ENTRIES, DOCS, query, kind)), byTask: names(docfiles.find(ENTRIES, DOCS, query, kind, (d) => docfiles.taskText(d, LEADER))) })),
    marks: [['import_catalog.py', 'cat port'], ['Catalog CATALOG', 'catalog'], ['aaaa', 'aa a'], ['\u0130stanbul', 'stan'], ['🚀 Catalog 🚀🚀', 'catalog 🚀']].map(([text, query]) => ({ text, query, ranges: docfiles.marks(text, query) })),
    listings: LISTINGS.map((listing) => ({ listing, rows: docfiles.folderRows(listing, '/home/demo/workspace/site/page.html'), up: docfiles.upRow(listing), line: docfiles.folderLine(listing), count: docfiles.folderCount(listing), pinButton: docfiles.pinButton(PINS, listing) })),
    findInputs: ['', '   ', ' plan ', 'a b c d e', 'a b c d e f', 'x'.repeat(80), 'x'.repeat(81), '🚀'.repeat(40), '🚀'.repeat(41)].map((typed) => ({ typed, ...docfiles.findInput(typed) })),
    answers: ANSWERS.map((answer) => ({ answer, rows: docfiles.foundRows(answer).map((r) => ({ ...r, under: docfiles.foundWhere(r) })), count: docfiles.findCount(answer), note: docfiles.findNote(answer) })),
    words: { emptyFind: docfiles.findEmpty('plan', 'site'), emptyFindHere: docfiles.findEmpty('plan', ''), placeholder: docfiles.findPlaceholder('site'), placeholderHere: docfiles.findPlaceholder('') },
    pins: PINS, pinRows: docfiles.pinRows(PINS, '/home/demo/workspace/site'), pinMatches: ['', 'site', 'old site', 'OLD', 'none'].map((typed) => ({ typed, paths: docfiles.pinMatches(PINS, typed).map((p) => p.path) })),
    sizes: SIZES.map((bytes) => ({ bytes, text: docfiles.sizeText(bytes) })),
    sources: SOURCES.map((text) => ({ text, lines: docfiles.lineCount(text), gutter: docfiles.gutter(docfiles.lineCount(text)) })),
    lineRanges: [['', ''], ['', 'a'], ['one\n', 'two\nthree'], ['one\ntwo\n', 'three\n']].map(([before, picked]) => ({ before, picked, words: docfiles.lineRange(before, picked) })),
    notes: [{ why: 'secret' }, { why: 'big', size: 5347738, limit: 2097152 }, { why: 'big', size: 2097153, limit: 2097152 }, { why: 'binary' }].map((doc) => ({ doc, text: docfiles.noteText(doc) })),
    parents: PARENTS.map((path) => ({ path, parent: docfiles.parentOf(path) })),
    folders: FOLDER_OF.map((doc) => ({ doc, folder: docfiles.folderOf(doc) })),
    modes: SESSIONS.flatMap((session) => STORED.map((stored) => ({ session, stored, mode: docfiles.mode(session, stored) }))),
    prefs: STORED.map((stored) => ({ stored, grouping: docfiles.pref(stored), view: docfiles.viewPref(stored), side: docfiles.sidePref(stored), expanded: docfiles.expandedPref(stored) })),
    sideShows: ['files', 'contents'].flatMap((want) => [true, false].map((hasContents) => ({ want, hasContents, shows: docfiles.sideShows(want, hasContents) }))),
    coloured: COLOURED.map(([unit, times, lang]) => ({ unit, times, lang, coloured: docfiles.coloured(unit.repeat(times), lang) })),
    toc: TOC.map(([call, key, value]) => ({ call, key, value, ...(call === 'set' ? (tocKeep.set(key, value), {}) : { open: tocKeep.opened(key, value) }) })),
    contents: PAGES.map(({ name, text }) => { const headings = markdown.render(text, { doc: true }).headings; return { name, source: text, headings: headings.length, list: headings.length ? contents(headings) : [] }; }),
  });
}

const generate = (root) => data.swiftFile('DocFilesParityData', [
  'Expected data for the native reader\'s Documents tab (parity slice Q10): what the page\'s own `prototype/docfiles.js` answers for made-up files and folders, and the',
  'contents list the page makes from the headings `prototype/markdown.js` reads (`headings` is the count its summary shows, `list` the rows it draws).',
  'Generated, do not edit: node tools/docfiles-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/DocFilesParityData.swift',
  'Offsets and lengths are JavaScript\'s (UTF-16 code units). Every name is invented.',
  'NOT COVERED, the port takes these from `prototype/template.html` itself: `taskDocuments` (By task also lists files under the home\'s data/ that no message named, and takes',
  'the newer of the last mention and the file\'s time), `sessionDocuments` (a file named again moves to its newest place), the type chips (only the types present are shown) and',
  'the list\'s count lines ("N of M files", "N files in M groups").',
], build(root));

module.exports = { build, generate };
if (require.main === module) process.stdout.write(generate(process.argv[2]));
