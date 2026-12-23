'use strict';

// node --test setup/node/machine.test.js
// The machine file (machine.js) and the home spellings (homealias.js). Folders and names here are invented.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');
const { readMachine, aliasProblem, init } = require('./machine');
const homealias = require('./homealias');

const dir = fs.mkdtempSync(path.join('/tmp', 'cn-'));
const write = (name, value) => { const file = path.join(dir, name); fs.writeFileSync(file, typeof value === 'string' ? value : JSON.stringify(value)); return file; };
const read = (file, platform = 'linux') => readMachine({ file, platform, env: {}, home: '/home/someone' });

test('no machine file: private on macOS (what Conn runs on today), shared anywhere else', () => {
  const missing = path.join(dir, 'absent.json');
  assert.equal(read(missing, 'darwin').tier, 'private');
  assert.equal(read(missing, 'linux').tier, 'shared');
  assert.equal(read(missing, 'darwin').source, 'default');
  assert.deepEqual(read(missing, 'darwin').home_aliases, []);
});

test('a valid file is read as written, whatever the platform', () => {
  const file = write('ok.json', { id: 'sigma', label: 'node one', tier: 'shared', home_aliases: ['/Users/someone', '/Users/someone'] });
  assert.deepEqual(read(file, 'darwin'), { id: 'sigma', label: 'node one', tier: 'shared', home_aliases: ['/Users/someone'], source: 'file', error: null });
  assert.equal(read(write('private.json', { tier: 'private' }), 'linux').tier, 'private', 'a person can say a Linux machine is private');
});

test('a file that cannot be used makes the machine shared, with one sentence saying why', () => {
  for (const [name, value, words] of [
    ['bad-json.json', '{nope', /not valid JSON/],
    ['array.json', '[]', /not an object/],
    ['no-tier.json', { id: 'x' }, /no valid "tier"/],
    ['odd-tier.json', { tier: 'public' }, /no valid "tier"/],
    ['odd-id.json', { tier: 'private', id: 'Sigma One' }, /"id"/],
    ['long-label.json', { tier: 'private', label: 'x'.repeat(41) }, /"label"/],
    ['too-many.json', { tier: 'private', home_aliases: ['/a/1', '/a/2', '/a/3', '/a/4', '/a/5'] }, /"home_aliases"/],
    ['short-alias.json', { tier: 'private', home_aliases: ['/Users'] }, /too short/],
    ['relative-alias.json', { tier: 'private', home_aliases: ['Users/x'] }, /absolute/],
    ['slash-alias.json', { tier: 'private', home_aliases: ['/Users/x/'] }, /plain path/],
    ['dots-alias.json', { tier: 'private', home_aliases: ['/Users/x/../y'] }, /plain path/],
  ]) {
    const machine = read(write(name, value), 'darwin');
    assert.equal(machine.tier, 'shared', name);
    assert.deepEqual(machine.home_aliases, [], name);
    assert.match(machine.error, words, name);
  }
});

test('an alias names a home folder: two folders deep, plain, absolute', () => {
  assert.equal(aliasProblem('/Users/someone'), null);
  for (const bad of ['/', '/Users', '', 'Users/x', '/Users/x/', '/Users//x', '/Users/x/.', 42, null]) assert.notEqual(aliasProblem(bad), null, String(bad));
});

test('machine.js prints the safe answer with status 0 and says why on stderr', () => {
  const file = write('cli-bad.json', '{nope');
  const run = (what) => spawnSync(process.execPath, [path.join(__dirname, 'machine.js'), what], { encoding: 'utf8', env: { ...process.env, CONN_MACHINE_FILE: file } });
  const tier = run('tier');
  assert.equal(tier.status, 0);
  assert.equal(tier.stdout, 'shared\n');
  assert.match(tier.stderr, /not valid JSON/);
  const good = write('cli-good.json', { id: 'sigma', tier: 'shared', home_aliases: ['/Users/someone', '/Users/other'] });
  const out = (what) => execFileSync(process.execPath, [path.join(__dirname, 'machine.js'), what], { encoding: 'utf8', env: { ...process.env, CONN_MACHINE_FILE: good } });
  assert.equal(out('id'), 'sigma\n');
  assert.equal(out('aliases'), '/Users/someone\n/Users/other\n');
  assert.equal(JSON.parse(out('json')).tier, 'shared');
  assert.equal(spawnSync(process.execPath, [path.join(__dirname, 'machine.js'), 'nope'], { encoding: 'utf8' }).status, 2);
});

test('init refuses an option that has no value, and writes nothing: init --id mac --tier is not a shared machine by typo', () => {
  const home = fs.mkdtempSync(path.join('/tmp', 'cn-'));
  const file = path.join(home, 'machine.json');
  const env = { CONN_MACHINE_FILE: file };
  for (const args of [['--id', 'mac', '--tier'], ['--id', 'mac', '--tier', ''], ['--id', 'mac', '--label'], ['--id', 'mac', '--alias'], ['--id', 'mac', '--alias', ''], ['--id']]) {
    assert.throws(() => init(args, { env, home }), new RegExp(`^Error: ${args.filter((item) => item.startsWith('--')).pop()} needs a value\\.$`), JSON.stringify(args));
    assert.equal(fs.existsSync(file), false, 'a refused init changes nothing: ' + JSON.stringify(args));
  }
  const cli = spawnSync(process.execPath, [path.join(__dirname, 'machine.js'), 'init', '--id', 'mac', '--tier'], { encoding: 'utf8', env: { ...process.env, ...env } });
  assert.equal(cli.status, 2);
  assert.match(cli.stderr, /--tier needs a value\./);
  assert.equal(cli.stdout, '');
  assert.equal(fs.existsSync(file), false);
  assert.equal(init(['--id', 'mac', '--tier', 'private'], { env, home }).machine.tier, 'private');
  assert.equal(JSON.parse(fs.readFileSync(file, 'utf8')).tier, 'private');
  assert.equal(init(['--id', 'node', '--label', 'a node', '--alias', '/Users/someone', '--force'], { env, home }).machine.tier, 'shared', 'with no --tier at all the default is shared');
});

// ---------------------------------------------------------------- home spellings

const alias = homealias.create({ homeDir: '/home/someone', aliases: ['/Users/someone'] });

test('both spellings of the home name one file, one folder and one pin', () => {
  assert.equal(alias.canonical('/Users/someone/work/plan.md'), '/home/someone/work/plan.md');
  assert.equal(alias.canonical('/home/someone/work/plan.md'), '/home/someone/work/plan.md');
  assert.equal(alias.canonical('/Users/someone'), '/home/someone');
  assert.equal(alias.canonical('/Users/someone/'), '/home/someone');
  assert.ok(alias.same('/Users/someone/a/b', '/home/someone/a/b'));
  assert.ok(!alias.same('/Users/someone/a/b', '/home/someone/a/c'));
});

test('only the home itself is mapped: a neighbour with the same start, another home and a path that climbs out are left as they came', () => {
  for (const value of ['/Users/someoneelse/x', '/Users/someone-else', '/home/other/x', '/Users', '/tmp/x']) assert.equal(alias.canonical(value), value, value);
  assert.equal(alias.canonical('/Users/someone/../other/x'), '/Users/someone/../other/x', 'a path that leaves the home is not rewritten');
  // Read lexically, this one lands in the home, so it maps; the reader's own checks then judge the real path it resolves to.
  assert.equal(alias.canonical('/Users/other/../someone/x'), '/home/someone/x');
});

test('no alias listed: nothing is ever mapped, so another machine\'s home is never taken for this one\'s', () => {
  const mac = homealias.create({ homeDir: '/Users/someone', aliases: [] });
  assert.equal(mac.canonical('/home/someone/x'), '/home/someone/x', 'a file of the node named in a Mac transcript stays a path the Mac does not have');
  assert.equal(mac.canonical('/Users/someone/x'), '/Users/someone/x');
  assert.deepEqual(mac.aliases, []);
  const same = homealias.create({ homeDir: '/home/someone', aliases: ['/home/someone', '/'] });
  assert.deepEqual(same.aliases, [], 'the home itself and the root are never aliases');
});

test('values that are not absolute paths pass through', () => {
  for (const value of ['relative/x', '', null, undefined, 7]) assert.equal(alias.canonical(value), value);
  assert.throws(() => homealias.create({ homeDir: 'x' }), /home folder/);
});
