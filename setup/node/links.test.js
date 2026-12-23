'use strict';

// node --test setup/node/links.test.js
// The links file of a private machine (links.js): what it may say, and that a shared machine opens none.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { readLinks, validateLink, MAX_LINKS } = require('./links');

const dir = () => fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'links-')));
const write = (value) => { const file = path.join(dir(), 'links.json'); fs.writeFileSync(file, typeof value === 'string' ? value : JSON.stringify(value)); return file; };
const MAC = { tier: 'private', id: 'mac' };

test('no links file means no links and no complaint; a file that cannot be read or parsed means no links and one sentence', () => {
  assert.deepEqual(readLinks({ file: path.join(dir(), 'none.json'), machine: MAC }).links, []);
  assert.deepEqual(readLinks({ file: path.join(dir(), 'none.json'), machine: MAC }).errors, []);
  for (const text of ['not json', '[]', '{"links":"x"}', '{}']) {
    const got = readLinks({ file: write(text), machine: MAC });
    assert.deepEqual(got.links, [], text);
    assert.equal(got.errors.length, 1, text);
  }
});

test('an ssh link and a socket link, with their defaults; keys this module does not know (the organizer\'s own) are ignored', () => {
  const got = readLinks({ file: write({ links: [
    { id: 'sigma', label: 'sigma-1', tier: 'shared', ssh: 'sigma', organizer_port: 18767, anything: { else: 1 } },
    { id: 'lab', tier: 'shared', socket: '/tmp/lab/peer.sock' },
    { id: 'other', label: ' Other ', tier: 'shared', ssh: 'me@other.example', dest: '/srv/conn', ssh_config: '/etc/ssh/lab_config', node_dir: '~/conn-s1-lab/node' },
  ] }), machine: MAC });
  assert.deepEqual(got.errors, []);
  assert.deepEqual(got.links, [
    { id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn' },
    { id: 'lab', label: 'lab', tier: 'shared', kind: 'socket', socket: '/tmp/lab/peer.sock' },
    { id: 'other', label: 'Other', tier: 'shared', kind: 'ssh', ssh: 'me@other.example', dest: '/srv/conn', node_dir: '~/conn-s1-lab/node', ssh_config: '/etc/ssh/lab_config' },
  ]);
});

test('an entry that breaks a rule is refused with its name, and the others stay', () => {
  const bad = [
    [{ id: 'Sigma', tier: 'shared', ssh: 'sigma' }, /short lower-case name/],
    [{ id: 'sigma', tier: 'private', ssh: 'sigma' }, /not built yet/],
    [{ id: 'sigma', ssh: 'sigma' }, /tier/],
    [{ id: 'sigma', tier: 'shared' }, /either "ssh".*or "socket"/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', socket: '/tmp/x' }, /not both/],
    [{ id: 'sigma', tier: 'shared', ssh: '-oProxyCommand=evil' }, /plain host alias/],
    [{ id: 'sigma', tier: 'shared', ssh: 'a b' }, /plain host alias/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', dest: '~/x; rm -rf /' }, /plain folder path/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', dest: '../x' }, /plain folder path/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', dest: '-x' }, /plain folder path/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', node_dir: '-x' }, /plain folder path/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', ssh_config: 'relative' }, /absolute path/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', node_dir: '~/x; id' }, /plain folder path/],
    [{ id: 'sigma', tier: 'shared', ssh: 'sigma', node_dir: '../x' }, /plain folder path/],
    [{ id: 'sigma', tier: 'shared', socket: 'relative.sock' }, /absolute path/],
    [{ id: 'sigma', tier: 'shared', socket: '/tmp/' + 'x'.repeat(120) }, /absolute path/],
    [{ id: 'sigma', label: 'x'.repeat(41), tier: 'shared', ssh: 'sigma' }, /label/],
    [{ id: 'mac', tier: 'shared', ssh: 'mac' }, /this machine itself/],
    ['text', /not an object/],
    [null, /not an object/],
  ];
  for (const [entry, why] of bad) {
    const checked = validateLink(entry, 0, { selfId: 'mac' });
    assert.match(checked.error || '', why, JSON.stringify(entry));
    assert.equal(checked.link, undefined);
  }
  const got = readLinks({ file: write({ links: [{ id: 'bad', tier: 'shared' }, { id: 'sigma', tier: 'shared', ssh: 'sigma' }, { id: 'sigma', tier: 'shared', ssh: 'sigma2' }] }), machine: MAC });
  assert.deepEqual(got.links.map((l) => l.id), ['sigma']);
  assert.equal(got.errors.length, 2, 'the broken entry and the one listed twice');
  assert.match(got.errors[1], /listed twice/);
});

test('the list is shared with Conn: an entry that is only Conn\'s, or a private one with no reader link, is skipped with no error', () => {
  const conn = { id: 'mbp', label: 'The MacBook', tier: 'private', herdr: { session: 'main', bin: 'herdr', far_socket: '~/.config/herdr/herdr.sock' } };
  const got = readLinks({ file: write({ links: [
    conn,
    { id: 'sigma', tier: 'shared', ssh: 'sigma' },
    { id: 'Plain', herdr: { session: 'x' } },                     // only a herdr object: not a reader link, whatever else it holds
    { id: 'quiet', tier: 'private' },                              // private and asking for no reader link
    { id: 'quiet2', tier: 'private', label: 5, organizer_port: 1 },
    { id: 'shared-herdr', tier: 'shared', herdr: { session: 'y' } },
  ] }), machine: MAC });
  assert.deepEqual(got.errors, []);
  assert.deepEqual(got.links.map((l) => l.id), ['sigma']);
  for (const entry of [conn, { id: 'quiet', tier: 'private' }, { herdr: {} }]) assert.deepEqual(validateLink(entry, 0, { selfId: 'mac' }), { skipped: true });
  const only = readLinks({ file: write({ links: [conn] }), machine: MAC });
  assert.deepEqual([only.links, only.errors], [[], []], 'a file with only Conn\'s entry is no fault line');
});

test('an entry that asks for a reader link is held to every rule, whatever else it carries; a herdr object is not a way round them', () => {
  const herdr = { session: 'main' };
  const bad = [
    [{ id: 'mbp', tier: 'private', ssh: 'mbp', herdr }, /not built yet/],
    [{ id: 'mbp', tier: 'private', socket: '/tmp/lab/peer.sock', herdr }, /not built yet/],
    [{ id: 'mbp', tier: 'private', ssh: 'mbp' }, /not built yet/],
    [{ id: 'mbp', herdr, ssh: 'mbp' }, /tier/],
    [{ id: 'mbp', tier: 'shared', ssh: '-oProxyCommand=evil', herdr }, /plain host alias/],
    [{ id: 'mbp', tier: 'private', ssh: null }, /not built yet/],
    [{ id: 'mbp', tier: 'shared', ssh: 'a', socket: '/tmp/x', herdr }, /not both/],
    [{ id: 'mbp', tier: 'private', herdr: 'not an object' }, null],     // a herdr that is no object is no Conn entry: private with no link is still skipped
    [{ id: 'mbp', tier: 'shared', herdr: [] }, /either "ssh".*or "socket"/],
    [{ id: 'mbp', tier: 'shared' }, /either "ssh".*or "socket"/],
    [{ id: 'mbp', ssh: 'mbp' }, /tier/],
  ];
  for (const [entry, why] of bad) {
    const checked = validateLink(entry, 0, { selfId: 'mac' });
    if (why === null) { assert.deepEqual(checked, { skipped: true }, JSON.stringify(entry)); continue; }
    assert.match(checked.error || '', why, JSON.stringify(entry));
    assert.equal(checked.link, undefined);
    assert.equal(checked.skipped, undefined);
  }
  const got = readLinks({ file: write({ links: [{ id: 'mbp', tier: 'private', ssh: 'mbp', herdr }, { id: 'sigma', tier: 'shared', ssh: 'sigma' }] }), machine: MAC });
  assert.deepEqual(got.links.map((l) => l.id), ['sigma']);
  assert.equal(got.errors.length, 1);
  assert.match(got.errors[0], /link "mbp" must say "tier": "shared"/);
});

test('a shared machine opens no link, whatever its links file says', () => {
  const entries = { links: [{ id: 'sigma', tier: 'shared', ssh: 'sigma' }] };
  const shared = readLinks({ file: write(entries), machine: { tier: 'shared', id: 'sigma' } });
  assert.deepEqual(shared.links, []);
  assert.match(shared.errors[0], /this machine is shared: a shared machine opens none/);
  assert.deepEqual(readLinks({ file: write({ links: [] }), machine: { tier: 'shared', id: 'sigma' } }).errors, [], 'an empty list on a shared machine is no mistake');
});

test('more links than the cap are refused whole', () => {
  const links = Array.from({ length: MAX_LINKS + 1 }, (_, i) => ({ id: 'm' + i, tier: 'shared', ssh: 'h' + i }));
  assert.deepEqual(readLinks({ file: write({ links }), machine: MAC }).links, []);
});

test('the cap counts the entries that ask for a reader link: Conn\'s own entries do not turn the reader\'s links off, and the file as a whole has a bound too', () => {
  const conn = (i) => ({ id: 'c' + i, tier: 'private', herdr: { session: 's' + i } });
  const mixed = [{ id: 'sigma', tier: 'shared', ssh: 'sigma' }, ...Array.from({ length: 12 }, (_, i) => conn(i))];
  const got = readLinks({ file: write({ links: mixed }), machine: MAC });
  assert.deepEqual(got.links.map((l) => l.id), ['sigma']);
  assert.deepEqual(got.errors, []);
  const nine = Array.from({ length: MAX_LINKS + 1 }, (_, i) => ({ id: 'm' + i, tier: 'shared', ssh: 'h' + i }));
  assert.deepEqual(readLinks({ file: write({ links: [...nine, conn(1)] }), machine: MAC }).links, [], 'nine reader links are refused whole, whatever else is listed');
  const huge = Array.from({ length: 65 }, (_, i) => conn(i));
  const refused = readLinks({ file: write({ links: huge }), machine: MAC });
  assert.deepEqual(refused.links, []);
  assert.match(refused.errors[0], /more than 64 entries/);
});

test('CONN_LINKS_FILE names the file', () => {
  const file = write({ links: [{ id: 'sigma', tier: 'shared', ssh: 'sigma' }] });
  assert.equal(readLinks({ env: { CONN_LINKS_FILE: file }, machine: MAC }).links.length, 1);
});
