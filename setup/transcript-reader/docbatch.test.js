'use strict';

// Tests for how a batch of comments on files and on replies is worded (prototype/docbatch.js). Run from the repo root:
//   node --test setup/transcript-reader/docbatch.test.js
// The file runs in a bare sandbox: no page, no server. The files, replies and words below are invented.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const d = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'docbatch.js'), 'utf8') + '\ndocBatch', {});

// live.clip, as the page has it: quoted words lose `, $ and \, runs of space become one, and a long quote is cut with an ellipsis.
const clip = (text, max) => { const t = text.replace(/[`$\\]/g, '').replace(/\s+/g, ' ').trim(); return t.length > max ? t.slice(0, max - 1).trimEnd() + '…' : t; };
const A = '/work/plans/launch.md', B = '/work/plans/risks.md';
const on = (file, section, passage, typed) => ({ pointer: d.pointer(file, section, passage, clip), typed });
const reply = typed => ({ pointer: 'Re your reply at 10:04 ("Three things."): ', typed });
const plain = typed => ({ pointer: '', typed });

test('a pointer reads as it always did: the file, then the section, then the part', () => {
  assert.equal(d.pointer(A, '', '', clip), 'Re the file /work/plans/launch.md: ');
  assert.equal(d.pointer(A, 'Goals', '', clip), 'Re the file /work/plans/launch.md, section "Goals": ');
  assert.equal(d.pointer(A, '', 'ship in May', clip), 'Re the file /work/plans/launch.md, the part "ship in May": ');
  assert.equal(d.pointer(A, 'Goals', 'ship in May', clip), 'Re the file /work/plans/launch.md, section "Goals", the part "ship in May": ');
});

test('quoted words are cleaned and cut as a reply\'s are', () => {
  assert.equal(d.pointer(A, 'Cost `$5`', 'a  b\nc', clip), 'Re the file /work/plans/launch.md, section "Cost 5", the part "a b c": ');
  const long = 'word '.repeat(40);
  assert.match(d.pointer(A, '', long, clip), /the part "(word ){19}word…": $/);
});

test('a pointer is read back into its file and what is said about it', () => {
  assert.deepEqual({ ...d.parse(d.pointer(A, 'Goals', 'ship in May', clip)) }, { note: '', file: A, detail: 'section "Goals", the part "ship in May"' });
  assert.deepEqual({ ...d.parse(d.pointer(A, 'Goals', '', clip)) }, { note: '', file: A, detail: 'section "Goals"' });
  assert.deepEqual({ ...d.parse(d.pointer(A, '', 'ship in May', clip)) }, { note: '', file: A, detail: 'the part "ship in May"' });
  assert.deepEqual({ ...d.parse(d.pointer(A, '', '', clip)) }, { note: '', file: A, detail: '' });
});

test('reading a pointer back survives quotes, commas and colons in the words and in the path', () => {
  const odd = d.parse(d.pointer('/work/my plans, v2: draft/launch.md', 'Part "A", the part "B"', 'say "no": then, "yes"', clip));
  assert.equal(odd.file, '/work/my plans, v2: draft/launch.md');
  assert.equal(odd.detail, 'section "Part "A", the part "B"", the part "say "no": then, "yes""');
  assert.equal(d.parse(d.pointer('/a/b: c.md', '', '', clip)).file, '/a/b: c.md');
});

test('a path that has the words of a pointer inside its name is still the file when its name goes on after them', () => {
  // Known limit: where a file name holds `, section "..."` or `, the part "..."` and what follows it in the pointer can be read as a section or a
  // part (the name ends with it, or a section or part comes after it), the text is all there is to read and the comment is read with the shorter
  // path. Nobody names a file so; everything else is exact.
  const tricky = '/notes/a, section "x".md';
  assert.equal(d.parse(d.pointer(tricky, '', '', clip)).file, tricky);
  assert.match(d.join([on(tricky, '', '', 'one'), on(tricky, '', '', 'two')]), /^Re the file \/notes\/a, section "x"\.md, 2 comments:\n/);
});

test('a pointer of the older page, kept in a batch before this, is read the same way', () => {
  // The words the page wrote before docbatch.js, byte for byte.
  assert.equal(d.parse('Re the file ~/data/x/plan.md, section "Part 1 of notes 2", the part "paragraph of invented text in pa": ').file, '~/data/x/plan.md');
  assert.equal(d.parse('Re the file ~/data/x/plan.md: ').detail, '');
});

test('a note for a comment written before a /clear stays with it', () => {
  const note = '[From session abcd1234, an earlier session in this pane; its log: /logs/abcd1234.jsonl] ';
  const read = d.parse(note + d.pointer(A, 'Goals', '', clip));
  assert.equal(read.note, note);
  assert.equal(read.file, A);
  assert.equal(read.detail, 'section "Goals"');
});

test('what is not a comment on a file is not read as one', () => {
  for (const other of ['', 'Re your reply at 10:04 ("Three things."): ', 'Re your step at 10:04 (Bash "ls"): ', 'Re the file /a/b.md', 'Re the file /a/b.md ', '[From session x] Re your reply: ', null, undefined]) {
    assert.equal(d.parse(other), null, String(other));
  }
});

test('the first words of a comment that has no file in front of it', () => {
  assert.equal(d.label('section "Goals"'), 'Section "Goals"');
  assert.equal(d.label('section "Goals", the part "ship in May"'), 'Section "Goals", the part "ship in May"');
  assert.equal(d.label('the part "ship in May"'), 'The part "ship in May"');
  assert.equal(d.label(''), 'The file as a whole');
});

test('no comment, and one comment, go as written', () => {
  assert.equal(d.join([]), '');
  assert.equal(d.join([on(A, 'Goals', 'ship in May', 'earlier please')]), 'Re the file /work/plans/launch.md, section "Goals", the part "ship in May": earlier please');
  assert.equal(d.join([reply('yes')]), 'Re your reply at 10:04 ("Three things."): yes');
  assert.equal(d.join([plain('hello')]), 'hello');
});

test('several comments on one file name it once, in the first line with the count', () => {
  const out = d.join([on(A, 'Goals', 'ship in May', 'earlier please'), on(A, 'Risks', '', 'add the vendor delay'), on(A, '', '', 'reads well')]);
  assert.equal(out, [
    'Re the file /work/plans/launch.md, 3 comments:',
    '',
    '1. Section "Goals", the part "ship in May": earlier please',
    '',
    '2. Section "Risks": add the vendor delay',
    '',
    '3. The file as a whole: reads well',
  ].join('\n'));
  assert.equal((out.match(/Re the file/g) || []).length, 1);
});

test('two comments on one file are the smallest batch that names it once', () => {
  assert.equal(d.join([on(A, 'Goals', '', 'one'), on(A, 'Risks', '', 'two')]),
    'Re the file /work/plans/launch.md, 2 comments:\n\n1. Section "Goals": one\n\n2. Section "Risks": two');
});

test('comments on two files, one each, keep their pointers: there is nothing repeated to say once', () => {
  const out = d.join([on(A, 'Goals', '', 'one'), on(B, 'Risks', '', 'two')]);
  assert.equal(out, '2 comments:\n\n1. Re the file /work/plans/launch.md, section "Goals": one\n\n2. Re the file /work/plans/risks.md, section "Risks": two');
});

test('a run on one file has a line of its own; the count line stays, and a comment on another file keeps its pointer', () => {
  const out = d.join([on(A, 'Goals', '', 'one'), on(A, 'Risks', '', 'two'), on(B, 'Costs', '', 'three')]);
  assert.equal(out, [
    '3 comments:',
    '',
    'Re the file /work/plans/launch.md, comments 1 to 2:',
    '',
    '1. Section "Goals": one',
    '',
    '2. Section "Risks": two',
    '',
    '3. Re the file /work/plans/risks.md, section "Costs": three',
  ].join('\n'));
});

test('each file in a row gets its own line, and the numbers run on through the whole message', () => {
  const out = d.join([on(A, 'Goals', '', 'one'), on(A, 'Risks', '', 'two'), on(B, 'Costs', '', 'three'), on(B, '', '', 'four')]);
  assert.equal(out, [
    '4 comments:',
    '',
    'Re the file /work/plans/launch.md, comments 1 to 2:',
    '',
    '1. Section "Goals": one',
    '',
    '2. Section "Risks": two',
    '',
    'Re the file /work/plans/risks.md, comments 3 to 4:',
    '',
    '3. Section "Costs": three',
    '',
    '4. The file as a whole: four',
  ].join('\n'));
});

test('a reply or a plain message between comments on a file ends the run: the file is named again after it', () => {
  const out = d.join([on(A, 'Goals', '', 'one'), reply('two'), on(A, 'Risks', '', 'three'), on(A, 'Costs', '', 'four'), plain('five')]);
  assert.equal(out, [
    '5 comments:',
    '',
    '1. Re the file /work/plans/launch.md, section "Goals": one',
    '',
    '2. Re your reply at 10:04 ("Three things."): two',
    '',
    'Re the file /work/plans/launch.md, comments 3 to 4:',
    '',
    '3. Section "Risks": three',
    '',
    '4. Section "Costs": four',
    '',
    '5. five',
  ].join('\n'));
});

test('a reply, then comments on a file: the reply is as it always was', () => {
  const out = d.join([reply('first'), on(A, 'Goals', '', 'two'), on(A, 'Risks', '', 'three')]);
  assert.equal(out, '3 comments:\n\n1. Re your reply at 10:04 ("Three things."): first\n\nRe the file /work/plans/launch.md, comments 2 to 3:\n\n2. Section "Goals": two\n\n3. Section "Risks": three');
});

test('a batch with no file in a row is worded as it always was', () => {
  const out = d.join([reply('one'), plain('two'), on(A, 'Goals', '', 'three'), reply('four')]);
  assert.equal(out, [
    '4 comments:',
    '',
    '1. Re your reply at 10:04 ("Three things."): one',
    '',
    '2. two',
    '',
    '3. Re the file /work/plans/launch.md, section "Goals": three',
    '',
    '4. Re your reply at 10:04 ("Three things."): four',
  ].join('\n'));
  // The old rule, written out: "N comments:", then each comment, pointer and words, numbered.
  const parts = [reply('a'), plain('b'), reply('c')];
  assert.equal(d.join(parts), `3 comments:\n\n` + parts.map((p, i) => `${i + 1}. ${p.pointer}${p.typed}`).join('\n\n'));
});

test('comments written before a /clear keep their note: one run per note, the note in front of its line', () => {
  const note = '[From session abcd1234, an earlier session in this pane; its log: /logs/abcd1234.jsonl] ';
  const earlier = (section, typed) => ({ pointer: note + d.pointer(A, section, '', clip), typed });
  // all in one earlier session: the note is in the first line
  assert.equal(d.join([earlier('Goals', 'one'), earlier('Risks', 'two')]),
    `${note}Re the file /work/plans/launch.md, 2 comments:\n\n1. Section "Goals": one\n\n2. Section "Risks": two`);
  // one earlier, one now: not the same run, so each keeps its own pointer, note and all
  assert.equal(d.join([earlier('Goals', 'one'), on(A, 'Risks', '', 'two')]),
    `2 comments:\n\n1. ${note}Re the file /work/plans/launch.md, section "Goals": one\n\n2. Re the file /work/plans/launch.md, section "Risks": two`);
});

test('runs: where comments in a row are about one file', () => {
  const pointers = parts => parts.map(p => p.pointer);
  const spans = runs => Array.from(runs, r => [r.from, r.to, r.file]);  // the sandbox's arrays are not this realm's: compare plain ones
  assert.equal(d.runs([]).length, 0);
  assert.equal(d.runs(pointers([on(A, '', '', 'x')])).length, 0);
  assert.equal(d.runs(pointers([on(A, '', '', 'x'), on(B, '', '', 'y')])).length, 0);
  assert.deepEqual(spans(d.runs(pointers([on(A, '', '', 'x'), on(A, 'S', '', 'y')]))), [[0, 1, A]]);
  assert.deepEqual(spans(d.runs(pointers([plain('w'), on(A, '', '', 'x'), on(A, 'S', '', 'y'), on(A, 'T', '', 'z'), reply('v'), on(B, '', '', 'u'), on(B, '', '', 't')]))),
    [[1, 3, A], [5, 6, B]]);
  assert.equal(d.runs(pointers([on(A, '', '', 'x'), reply('w'), on(A, '', '', 'y')])).length, 0);
});

test('the numbers of one message are the batch list\'s numbers: comment N in the message is row N in the list', () => {
  const parts = [reply('one'), on(A, 'Goals', '', 'two'), on(A, 'Risks', '', 'three'), plain('four'), on(B, 'Costs', '', 'five')];
  const out = d.join(parts);
  const numbered = out.split('\n').filter(l => /^\d+\. /.test(l)).map(l => l.slice(0, l.indexOf('.')));
  assert.deepEqual(numbered, ['1', '2', '3', '4', '5']);
  assert.equal(out.split('\n')[0], '5 comments:');
});

test('a long file name makes the message shorter, not longer: it was in every comment', () => {
  const file = '/Users/someone/projects/a-long-folder-name/with/more/folders/and-a-long-document-name.md';
  const parts = [on(file, 'One', '', 'a'), on(file, 'Two', '', 'b'), on(file, 'Three', '', 'c')];
  const old = `3 comments:\n\n` + parts.map((p, i) => `${i + 1}. ${p.pointer}${p.typed}`).join('\n\n');
  const now = d.join(parts);
  assert.ok(now.length < old.length - 2 * file.length, `${now.length} against ${old.length}`);
  assert.equal(now.split(file).length - 1, 1);
});

// ---------------------------------------------------------------- comments on a reply (2026-11-19)
// The page keeps each comment's pointer twice, whole and without its part (`bare`), as live.pointer writes them, so the replies below are made by the page's own live.pointer.

const liveSource = fs.readFileSync(path.join(__dirname, 'prototype', 'live.js'), 'utf8');
const live = (() => {
  const sandbox = {
    location: { protocol: 'http:', hostname: 'localhost', reload() {} },
    document: { hidden: false, querySelector: () => null, activeElement: { tagName: 'BODY' }, addEventListener() {} },
    sessionStorage: { getItem: () => null, setItem() {} },
    fetch: async () => ({ ok: true, status: 200, json: async () => ({}) }),
    AbortController, URLSearchParams, setTimeout: () => 0, Date, JSON, Math, Number, Error, Promise, Intl, RegExp, String, Array, Object, setInterval: () => 0,
  };
  return vm.runInContext(liveSource + '\nlive;', vm.createContext(sandbox));
})();

// A reply of the day, at 10:04 local time (live.pointer names a reply of another day with its date, which these words do not need to show).
const AT = (() => { const d = new Date(); d.setHours(10, 4, 0, 0); return d.getTime() / 1000; })();
const NOTE = "[From before this session's last compaction; its log: /logs/abcd1234.jsonl] ";
const EARLIER = '[From session abcd1234, an earlier session in this pane; its log: /logs/abcd1234.jsonl] ';
const THREE = 'Three things.\n\n- Which room goes first?\n- Keep the old lamp?';
const ASKS = ['- Which room goes first?', '- Keep the old lamp?'];
// A comment on a reply: held (the session still has it) or not (a note in front, and what it asked in the pointer), as the page's replyTarget makes its pointer.
const onReply = (passage, typed, { held = true, note = NOTE, at = AT, text = THREE, asks = ASKS } = {}) => {
  const earlier = held ? '' : note;
  return { pointer: earlier + live.pointer(at, text, passage, !held, asks), bare: earlier + live.pointer(at, text, '', !held, asks), typed };
};
const HELD = 'Re your reply at 10:04 ("Three things.")';
const GONE = `${NOTE}${HELD}, which asked: "- Which room goes first? / - Keep the old lamp?"`;

test('a reply the session holds is named once, with the count, and each comment carries only its part', () => {
  const out = d.join([onReply('Kitchen', 'first'), onReply('the lamp', 'second'), onReply('', 'whole')]);
  assert.equal(out, [
    `${HELD}, 3 comments:`,
    '',
    '1. The part "Kitchen": first',
    '',
    '2. The part "the lamp": second',
    '',
    '3. The reply as a whole: whole',
  ].join('\n'));
});

test('a reply the session no longer holds is named once with its note and what it asked (the sentence the owner asked for)', () => {
  const parts = [onReply('Kitchen', 'first', { held: false }), onReply('the lamp', 'second', { held: false })];
  assert.equal(parts[0].pointer, `${GONE}, the part "Kitchen": `, 'the pointer is the old one, byte for byte');
  const out = d.join(parts);
  assert.equal(out, `${GONE}, 2 comments:\n\n1. The part "Kitchen": first\n\n2. The part "the lamp": second`);
  assert.equal((out.match(/\[From before/g) || []).length, 1);
  assert.equal((out.match(/which asked/g) || []).length, 1);
  assert.equal((out.match(/Re your reply/g) || []).length, 1);
  // a reply that asked nothing is named by how it began
  const began = [onReply('a', 'one', { held: false, asks: [] }), onReply('b', 'two', { held: false, asks: [] })];
  const beganHead = `${NOTE}Re your reply at 10:04, which began: "Three things. - Which room goes first? - Keep the old lamp?"`;
  assert.equal(d.join(began), `${beganHead}, 2 comments:\n\n1. The part "a": one\n\n2. The part "b": two`);
  assert.equal((d.join(began).match(/which began/g) || []).length, 1);
});

test('a comment written before a /clear carries the earlier session note, and only comments on that reply and that session are one run', () => {
  const earlier = (passage, typed) => onReply(passage, typed, { held: false, note: EARLIER });
  assert.equal(d.join([earlier('a', 'one'), earlier('b', 'two')]), `${EARLIER}${HELD}, which asked: "- Which room goes first? / - Keep the old lamp?", 2 comments:\n\n1. The part "a": one\n\n2. The part "b": two`);
  // the same reply, written before and after the clear: two different notes, two pointers
  const out = d.join([earlier('a', 'one'), onReply('b', 'two', { held: false })]);
  assert.match(out, /^2 comments:\n\n1\. \[From session abcd1234[^\]]*\] Re your reply[^\n]*\n\n2\. \[From before[^\]]*\] Re your reply/);
  assert.equal(d.runs([earlier('a', 'one'), onReply('b', 'two', { held: false })]).length, 0);
});

test('comments on two replies in a row are two runs, each named once, the numbers running on', () => {
  const other = { text: 'Second reply.\n\n- Who signs off?', asks: ['- Who signs off?'], at: AT + 300 };
  const out = d.join([onReply('a', 'one', { held: false }), onReply('b', 'two', { held: false }), onReply('c', 'three', { held: false, ...other }), onReply('d', 'four', { held: false, ...other })]);
  assert.equal(out, [
    '4 comments:',
    '',
    `${GONE}, comments 1 to 2:`,
    '',
    '1. The part "a": one',
    '',
    '2. The part "b": two',
    '',
    `${NOTE}Re your reply at 10:09 ("Second reply."), which asked: "- Who signs off?", comments 3 to 4:`,
    '',
    '3. The part "c": three',
    '',
    '4. The part "d": four',
  ].join('\n'));
});

test('a comment on one reply, another reply, then the first again is three pointers: nothing is repeated in a row', () => {
  const other = { text: 'Second reply.', asks: [], at: AT + 300 };
  const parts = [onReply('a', 'one', { held: false }), onReply('b', 'two', { held: false, ...other }), onReply('c', 'three', { held: false })];
  assert.equal(d.runs(parts).length, 0);
  assert.equal(d.join(parts), '3 comments:\n\n' + parts.map((p, i) => `${i + 1}. ${p.pointer}${p.typed}`).join('\n\n'));
});

test('one comment on a reply goes as it always did', () => {
  const [one] = [onReply('Kitchen', 'only', { held: false })];
  assert.equal(d.join([one]), `${GONE}, the part "Kitchen": only`);
  assert.equal(d.join([onReply('', 'whole')]), `${HELD}: whole`);
});

test('a plain message or a step between comments on a reply ends the run, and the reply is named again after it', () => {
  const step = { pointer: 'Re your step at 10:05 (Bash "ls"): ', bare: 'Re your step at 10:05 (Bash "ls"): ', typed: 'why this?' };
  const out = d.join([onReply('a', 'one'), onReply('b', 'two'), step, onReply('c', 'three'), plain('four'), onReply('d', 'five')]);
  assert.equal(out, [
    '6 comments:',
    '',
    `${HELD}, comments 1 to 2:`,
    '',
    '1. The part "a": one',
    '',
    '2. The part "b": two',
    '',
    '3. Re your step at 10:05 (Bash "ls"): why this?',
    '',
    `4. ${HELD}, the part "c": three`,
    '',
    '5. four',
    '',
    `6. ${HELD}, the part "d": five`,
  ].join('\n'));
});

test('a reply and a file in a row are each named once', () => {
  const out = d.join([onReply('a', 'one', { held: false }), onReply('b', 'two', { held: false }), on(A, 'Goals', '', 'three'), on(A, 'Risks', '', 'four')]);
  assert.equal(out, [
    '4 comments:',
    '',
    `${GONE}, comments 1 to 2:`,
    '',
    '1. The part "a": one',
    '',
    '2. The part "b": two',
    '',
    'Re the file /work/plans/launch.md, comments 3 to 4:',
    '',
    '3. Section "Goals": three',
    '',
    '4. Section "Risks": four',
  ].join('\n'));
});

test('a reply and a file are never taken for one another', () => {
  assert.equal(d.target(onReply('a', 'x')).kind, 'reply');
  assert.equal(d.target(on(A, 'Goals', '', 'x')).kind, 'file');
  assert.equal(d.target(plain('x')), null);
  assert.equal(d.target({ pointer: 'Re your step at 10:05 (Bash "ls"): ', typed: 'x' }), null);
  assert.equal(d.runs([onReply('a', 'x'), on(A, '', '', 'y')]).length, 0);
});

test('the head of a reply comes from the pointer kept without its part, so words with quotes, commas and colons in the reply cannot cut it short', () => {
  const odd = { text: 'He said "go, the part "x": now"\n\n- Which "one", the part "y"?', asks: ['- Which "one", the part "y"?'] };
  const parts = [onReply('say "no": then, "yes"', 'one', { held: false, ...odd }), onReply('', 'two', { held: false, ...odd })];
  const head = parts[0].bare.slice(0, -2);
  assert.equal(d.target(parts[0]).head, head);
  assert.equal(d.target(parts[0]).detail, 'the part "say "no": then, "yes""');
  assert.equal(d.target(parts[1]).detail, '');
  assert.equal(d.join(parts), `${head}, 2 comments:\n\n1. The part "say "no": then, "yes"": one\n\n2. The reply as a whole: two`);
});

test('a comment kept by an older page, with no pointer-without-part beside it, is read from its pointer', () => {
  const kept = (passage, typed) => { const p = onReply(passage, typed, { held: false }); return { pointer: p.pointer, typed }; };
  assert.equal(d.join([kept('a', 'one'), kept('', 'two')]), `${GONE}, 2 comments:\n\n1. The part "a": one\n\n2. The reply as a whole: two`);
  // a pointer-without-part that is not the start of the pointer is not trusted: what goes out is the pointer, so the pointer is what is read
  const odd = d.target({ pointer: `${HELD}, the part "a": `, bare: 'Re your reply at 11:00 ("Other."): ', typed: 'x' });
  assert.deepEqual([odd.head, odd.detail], [HELD, 'the part "a"']);
});

test('the batch list line for a reply is short: its time and words, without the note or the questions, with the whole in its title', () => {
  const [run] = d.runs([onReply('a', 'one', { held: false }), onReply('b', 'two', { held: false })]);
  assert.equal(run.kind, 'reply');
  assert.equal(run.text, HELD);
  assert.equal(run.title, GONE);
  assert.deepEqual([run.from, run.to], [0, 1]);
  const [file] = d.runs([on(A, 'Goals', '', 'one'), on(A, 'Risks', '', 'two')]);
  assert.equal(file.text, `Re the file ${A}`);
  assert.equal(file.title, A);
  assert.equal(d.label('', 'reply'), 'The reply as a whole');
  assert.equal(d.label('the part "x"', 'reply'), 'The part "x"');
});

test('the same comments in a message are shorter than the old message by the repeated head, once for each comment after the first', () => {
  const parts = [onReply('a', 'x', { held: false }), onReply('b', 'y', { held: false }), onReply('c', 'z', { held: false })];
  const old = '3 comments:\n\n' + parts.map((p, i) => `${i + 1}. ${p.pointer}${p.typed}`).join('\n\n');
  const now = d.join(parts);
  const head = parts[0].bare.slice(0, -2);
  assert.ok(now.length < old.length - 2 * head.length, `${now.length} against ${old.length}`);
  assert.equal(now.split(head).length - 1, 1);
});
