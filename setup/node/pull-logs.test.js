'use strict';
// pull-logs.sh prints commands and runs nothing; what its filters copy is checked by running the printed rsync from one local folder to another. No ssh, no socket.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');

const SCRIPT = path.join(__dirname, 'pull-logs.sh');
const temp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'conn-pull-'));
const printed = (args, env = {}) => execFileSync('bash', [SCRIPT, ...args], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: '/home/someone', ...env } });
const commands = (text) => text.split('\n').filter((line) => line && !line.startsWith('#'));

test('it prints a dry run before the copy, with the strict ssh options and nothing that deletes, follows a link or dials back', () => {
  const [mkdir, dry, copy, owner, ...more] = commands(printed(['sigma-alias']));
  assert.deepEqual(more, []);
  assert.equal(owner, "chmod -R go-rwx '/home/someone/.config/conn-transcript-reader/store/peer-logs/sigma'");
  assert.equal(mkdir, "( umask 077; mkdir -p '/home/someone/.config/conn-transcript-reader/store/peer-logs/sigma' )");
  assert.ok(dry.startsWith('rsync -n -v -rtz '));
  assert.ok(copy.startsWith('( umask 077; rsync -v -rtz '));
  for (const line of [dry, copy]) {
    for (const word of ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'ForwardAgent=no', 'ForwardX11=no', 'ClearAllForwardings=yes', ' sigma-alias:./ ', '--max-size=512m']) assert.ok(line.includes(word), word);
    // --chmod too: macOS's openrsync rejects the F600,D700 form, and the whole copy fails.
    assert.doesNotMatch(line, /\s-(a|l|L|k|K|R)\b|--chmod|--delete|--remove|--links|--copy-links|RemoteForward/);
  }
});

test('the store folder follows CONN_READER_STORE_DIR, and a bad host or folder is refused', () => {
  assert.match(printed(['box'], { CONN_READER_STORE_DIR: '/srv/my store' }), /'\/srv\/my store\/peer-logs\/sigma\/'/);
  for (const [args, env] of [[[]], [['-oProxyCommand=x']], [['box;true']], [['box', 'second']], [['box'], { CONN_READER_STORE_DIR: 'relative' }], [['box'], { CONN_READER_STORE_DIR: "/a'b" }]]) {
    const run = spawnSync('bash', [SCRIPT, ...args], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: '/home/someone', ...env } });
    assert.equal(run.status, 2, JSON.stringify([args, env]));
    assert.doesNotMatch(run.stdout, /^rsync|; rsync|^chmod/m, JSON.stringify([args, env]));
  }
});

const hasRsync = spawnSync('rsync', ['--version']).status === 0;

test('the printed filters copy the session logs of .claude and .claude-* and nothing else', { skip: hasRsync ? false : 'no rsync here' }, () => {
  const far = temp();
  const store = temp();
  const put = (name, text = '{}\n') => { const file = path.join(far, name); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); return file; };
  const wanted = ['.claude/projects/-work/one.jsonl', '.claude/projects/-work/one/subagents/agent-1.jsonl', '.claude-second/projects/-other/two.jsonl'];
  for (const name of wanted) put(name);
  for (const name of ['.claude/history.jsonl', '.claude/settings.json', '.claude.json', '.claude/projects/-work/memory/note.md', '.claudex/projects/-w/three.jsonl',
    'work/.claude/projects/-w/four.jsonl', 'projects/-w/five.jsonl', 'notes.jsonl']) put(name);
  fs.symlinkSync(put('elsewhere/six.jsonl'), path.join(far, '.claude/projects/-work/linked.jsonl'));
  fs.symlinkSync(path.join(far, 'elsewhere'), path.join(far, '.claude/projects/-linked'));
  // Readable by everyone on the far side, whatever umask this test started under.
  for (const entry of fs.readdirSync(far, { recursive: true, withFileTypes: true })) if (!entry.isSymbolicLink()) fs.chmodSync(path.join(entry.parentPath, entry.name), entry.isDirectory() ? 0o755 : 0o644);

  const lines = (into) => commands(printed(['farbox'], { CONN_READER_STORE_DIR: into })).map((line) => line.replace(' farbox:./ ', ` '${far}/' `));
  // A loose umask stands in for macOS's openrsync, which does not apply the one the printed lines set.
  const run = (line) => execFileSync('bash', ['-c', `umask 022; ${line.replace('umask 077; ', '')}`], { encoding: 'utf8' });
  const under = (into) => fs.readdirSync(path.join(into, 'peer-logs', 'sigma'), { recursive: true, withFileTypes: true });
  const copied = () => under(store).filter((entry) => !entry.isDirectory()).map((entry) => path.relative(path.join(store, 'peer-logs', 'sigma'), path.join(entry.parentPath, entry.name))).sort();
  const othersMayUse = (into) => [path.join(into, 'peer-logs', 'sigma'), ...under(into).map((entry) => path.join(entry.parentPath, entry.name))].filter((name) => fs.statSync(name).mode & 0o077);
  const [mkdir, dry, copy, owner] = lines(store);
  run(mkdir);
  run(dry);
  assert.deepEqual(copied(), []);
  run(copy);
  assert.deepEqual(copied(), [...wanted].sort());
  run(owner);
  assert.deepEqual(othersMayUse(store), []);
  fs.appendFileSync(path.join(far, wanted[0]), '{"more":1}\n');
  run(copy);
  run(owner);
  assert.equal(fs.readFileSync(path.join(store, 'peer-logs', 'sigma', wanted[0]), 'utf8'), '{}\n{"more":1}\n');
  assert.deepEqual(othersMayUse(store), []);
  // And as printed, with the umask each line sets itself.
  const asPrinted = temp();
  for (const line of lines(asPrinted)) execFileSync('bash', ['-c', line], { encoding: 'utf8' });
  assert.deepEqual(othersMayUse(asPrinted), []);
});
