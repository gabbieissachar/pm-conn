'use strict';

// node --test setup/node/peershape-drift.test.js
// The shape a node's answers are rebuilt from at the boundary between two machines (setup/transcript-reader/peershape.js) is a list of the fields the page reads. The builder is
// another program (prototype/build_prototype.py) that adds a field to a turn when a feature needs one. This test builds a conversation with the real builder from a made-up transcript
// that uses what a turn can hold (tools of every kind, a diff, a question, a keyed answer, a wake-up, a message queued while the agent worked, a reminder), and holds the two together:
//   - every field the builder wrote into a turn or a step is either allowed by the shape or listed in INERT (left out on purpose, with its reason): a field added later fails here
//     until someone decides which; and
//   - what the shape lets through is the builder's own turn, field for field and value for value, less INERT: nothing the page needs is lost at the door.
// A lab (lab.js), real Python builder, no network, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const shape = require('../transcript-reader/peershape');
const { makeLab } = require('./lab');

const ID = 'bbbbbbbb-2222-4222-8222-222222222222';
const CWD = '/lab/alpha';

// The records of a Claude Code log that make the turns below.
function records(home) {
  let n = 0;
  const at = () => new Date(Date.UTC(2026, 11, 7, 10, 0, 0) + (n += 7) * 1000).toISOString();
  const base = (extra) => ({ sessionId: ID, cwd: CWD, timestamp: at(), uuid: `u${String(n).padStart(8, '0')}x`, version: '2.0', gitBranch: 'main', ...extra });
  const out = [];
  const user = (text) => out.push(base({ type: 'user', message: { role: 'user', content: text } }));
  const say = (text, tools = []) => {
    const content = [...(text ? [{ type: 'text', text }] : []), ...tools.map(([name, input], i) => ({ type: 'tool_use', id: `toolu_${n}_${i}`, name, input }))];
    out.push(base({ type: 'assistant', message: { role: 'assistant', content } }));
    return content.filter((c) => c.type === 'tool_use').map((c) => c.id);
  };
  const result = (id, text, error = false) => out.push(base({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: text, is_error: error }] } }));
  user('Please look at /lab/alpha/notes.md and fix the build');
  let ids = say('I will read it first.', [['Read', { file_path: '/lab/alpha/notes.md' }], ['Bash', { command: 'ls -la', description: 'list' }], ['Grep', { pattern: 'TODO', path: '/lab/alpha' }], ['Bash', { command: 'false' }]]);
  result(ids[0], '# Notes\nTODO: fix'); result(ids[1], 'total 0\nfile1\nfile2'); result(ids[2], 'a.js:1: TODO'); result(ids[3], 'exit 1\nboom', true);
  ids = say('Now editing.', [['Edit', { file_path: '/lab/alpha/a.js', old_string: 'a\nb', new_string: 'a\nc\nd' }], ['Write', { file_path: '/lab/alpha/b.md', content: '# B\nline\n' }], ['TodoWrite', { todos: [{ content: 'x', status: 'pending', activeForm: 'doing x' }] }], ['Task', { description: 'sub', prompt: 'do it', subagent_type: 'general' }], ['WebFetch', { url: 'https://example.com', prompt: 'p' }], ['Read', { file_path: '/lab/alpha/.gitignore' }]]);
  for (const id of ids) result(id, 'ok');
  say('Done. Should I also update the docs? Which of these do you want:\n\n1. Keep the intro\n2. Cut the intro\n\nReply with A1 and A2.');
  user('A1: keep. A2: cut.');
  say('Understood. See /lab/alpha/b.md and ' + home + '/notes/plan.md for the result.\n\n```js\nconsole.log(1)\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |');
  user('<task-notification>\nfirstmate watcher wake\nsignal: /home/state/t1.status\n</task-notification>');
  say('Woke. Nothing to do.');
  out.push(base({ type: 'attachment', attachment: { type: 'queued_command', prompt: 'one more thing', commandMode: 'prompt' } }));
  say('Sure.');
  user('<system-reminder>be careful</system-reminder> hello again');
  say('Hi.');
  return out;
}

// Every key of every object under `value`, by path ("steps[].k"), with the JSON type of its values.
function keysOf(value, prefix, found) {
  if (Array.isArray(value)) { for (const item of value) keysOf(item, prefix + '[]', found); return found; }
  if (value && typeof value === 'object') {
    for (const [key, inner] of Object.entries(value)) {
      const where = prefix ? `${prefix}.${key}` : key;
      (found[where] ||= new Set()).add(Array.isArray(inner) ? 'array' : inner === null ? 'null' : typeof inner);
      keysOf(inner, where, found);
    }
  }
  return found;
}

test('the real builder writes no field of a turn or a step that the shape neither allows nor lists as left out, and the shape keeps the rest whole', async (t) => {
  const lab = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1' });
  t.after(() => lab.stop());
  const folder = path.join(lab.home, '.claude', 'projects', '-lab-alpha');
  fs.mkdirSync(path.join(lab.home, 'notes'), { recursive: true });
  fs.writeFileSync(path.join(lab.home, 'notes', 'plan.md'), '# Plan\nthe plan\n');
  fs.writeFileSync(path.join(folder, ID + '.jsonl'), records(lab.home).map((r) => JSON.stringify(r)).join('\n') + '\n');
  const outDir = path.join(lab.root, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(outDir, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), `${ID}\n`);
  const built = lab.run('setup/node/node.sh', 'build');
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const original = JSON.parse(fs.readFileSync(path.join(outDir, 'live', 's', ID + '.json'), 'utf8'));
  assert.ok(original.exchanges.length >= 3, `a conversation of several turns (${original.exchanges.length})`);

  const found = keysOf(original.exchanges, 'ex', {});
  const stepKeys = Object.keys(found).filter((k) => /^ex\[\]\.steps\[\]\.[^.]+$/.test(k)).map((k) => k.split('.').pop());
  const turnKeys = Object.keys(found).filter((k) => /^ex\[\]\.[^.]+$/.test(k)).map((k) => k.split('.')[1]);
  assert.ok(turnKeys.length >= 15 && stepKeys.length >= 8, `the fixture uses enough of the builder: ${turnKeys.length} turn fields, ${stepKeys.length} step fields (${stepKeys.join(' ')})`);

  const allowed = new Set(shape.exchangeKeys());
  const inert = new Set(Object.keys(shape.INERT));
  const unknown = turnKeys.filter((key) => !allowed.has(key) && !inert.has(key));
  assert.deepEqual(unknown, [], 'the builder wrote a field of a turn that peershape.js neither allows nor lists in INERT: decide which, with the reason');
  const stepAllowed = new Set(Object.keys(shape.specs.step.fields));
  assert.deepEqual(stepKeys.filter((key) => !stepAllowed.has(key)), [], 'the builder wrote a field of a step that peershape.js does not allow');

  // and what the shape lets through is the builder's turn, less what is left out on purpose
  const { value, dropped } = shape.shapeConversation(original, { id: ID });
  assert.equal(dropped, 0, 'nothing of the builder\'s output was malformed');
  const less = (turn) => Object.fromEntries(Object.entries(turn).filter(([key]) => !inert.has(key)));
  assert.deepEqual(value.exchanges, original.exchanges.map(less), 'every turn comes through whole');
  assert.ok(Object.keys(original.documents || {}).length > 0, 'the fixture names files');
  assert.deepEqual(value.documents, original.documents, 'and every file the conversation names, with the fields the builder gives it');
  assert.deepEqual(Object.keys(value).sort(), ['documents', 'exchanges', 'file', 'home', 'id', 'ids', 'where'], 'and of the conversation only what the shape names');
  for (const key of Object.keys(original)) if (!['exchanges', 'file', 'home', 'id', 'ids', 'where', 'documents', 'leader', 'agent'].includes(key)) assert.fail(`the builder writes a top-level field "${key}" of a conversation that the shape does not name`);
  // the output of the tool steps, which the builder writes apart from the turns (out/steps/<id>.json) and another machine asks for when a step opens: every entry comes through
  const { outputs } = JSON.parse(fs.readFileSync(path.join(outDir, 'steps', ID + '.json'), 'utf8'));
  assert.ok(Object.keys(outputs).length >= 3, `the fixture's steps have output (${Object.keys(outputs).length})`);
  const shaped = shape.shapeAnswer('steps', { outputs });
  assert.equal(shaped.dropped, 0, 'no key or value of the builder\'s is outside the shape');
  assert.deepEqual(shaped.value, { outputs });

  // the types of what came through are the ones the shape checks (a field of another type would have been left out above)
  assert.ok(original.exchanges.some((e) => e.steps && e.steps.some((s) => s.d)), 'a diff was among the steps');
  assert.ok(original.exchanges.some((e) => e.steps && e.steps.some((s) => s.f)), 'a failed step was among them');
});

// The record a leader's conversation carries (build_prototype.leader_info, build_cache's `more`), from the real builder over a made-up Firstmate home.
test('a leader\'s conversation: the task names, states and files the real builder writes come through the shape whole', async (t) => {
  const lab = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1' });
  t.after(() => lab.stop());
  // The lab is under /tmp, which macOS links to /private/tmp: the builder shows a folder under HOME from ~/ only when HOME is spelled as the folder resolves.
  lab.env.HOME = fs.realpathSync(lab.home);
  const home = path.join(lab.env.HOME, 'fm');
  for (const name of ['data/fix-a', 'data/many', 'state', 'projects']) fs.mkdirSync(path.join(home, name), { recursive: true });
  fs.writeFileSync(path.join(home, 'data', 'backlog.md'), '## In flight\n- [ ] fix-a - Fix the alpha build (repo: alpha) (since 2026-10-26)\n## Queued\n- [ ] many - Sort many notes\n');
  fs.writeFileSync(path.join(home, 'data', 'done-archive.md'), '- [x] old-b - Finished work (repo: alpha)\n');
  fs.writeFileSync(path.join(home, 'data', 'fix-a', 'findings.md'), '# Findings\n');
  for (let i = 0; i < 402; i++) fs.writeFileSync(path.join(home, 'data', 'many', `note-${i}.md`), '# Note\n');
  const at = (s) => new Date(Date.UTC(2026, 11, 7, 10, 0, s)).toISOString();
  const base = { sessionId: ID, cwd: home, version: '2.0', gitBranch: 'main' };
  const log = [
    { ...base, type: 'user', uuid: 'u1x00000', timestamp: at(0), message: { role: 'user', content: 'How is fix-a going?' } },
    { ...base, type: 'assistant', uuid: 'a1x00000', timestamp: at(5), message: { role: 'assistant', content: [{ type: 'text', text: 'fix-a builds now.' }] } },
  ];
  fs.writeFileSync(path.join(lab.home, '.claude', 'projects', '-lab-alpha', ID + '.jsonl'), log.map((r) => JSON.stringify(r)).join('\n') + '\n');
  const outDir = path.join(lab.root, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(outDir, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), `${ID}\n`);
  const built = lab.run('setup/node/node.sh', 'build');
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const original = JSON.parse(fs.readFileSync(path.join(outDir, 'live', 's', ID + '.json'), 'utf8'));
  assert.ok(original.leader, 'the builder took the folder for a leader\'s home');

  const { value, dropped } = shape.shapeConversation(original, { id: ID });
  assert.equal(dropped, 0, 'nothing of the builder\'s output was malformed');
  const named = new Set([...Object.keys(shape.specs.leader.fields), 'board']);
  assert.deepEqual(Object.keys(original.leader).filter((key) => !named.has(key)), [], 'the builder wrote a field of a leader record that peershape.js does not name');
  const { board, tasks, ...record } = original.leader;
  const keptTasks = Object.fromEntries(Object.entries(tasks).map(([id, { archived, ...task }]) => [id, task]));
  assert.deepEqual(value.leader, { ...record, tasks: keptTasks }, 'the record comes through whole, less the board and the archive flag');
  assert.equal(value.leader.dir, '~/fm');
  assert.deepEqual(value.leader.tasks['fix-a'], { title: 'Fix the alpha build', state: 'In flight' });
  assert.deepEqual(value.leader.tasks['old-b'], { title: 'Finished work', state: 'Done' });
  assert.equal(value.leader.tasks.many.more, 2, 'the files the task folder left out');
  assert.equal(value.exchanges[0].tags[0][0], 'fix-a', 'the turn carries its task');
  assert.ok(Object.values(value.documents).some((d) => d.name === 'findings.md' && d.dir === '~/fm/data/fix-a'), 'a task file no turn named is listed');
});
