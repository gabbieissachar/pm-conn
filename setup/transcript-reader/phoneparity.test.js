'use strict';

// node --test setup/transcript-reader/phoneparity.test.js
// A phone opens what the computer opens: every kind of file, in every folder the computer may read (a session's scratchpad in a temp folder, a folder of the home folder, a dot folder), and
// is refused what the computer is refused. CONN_READER_PHONE_ROOTS narrows the phone to named folders. A whole node of the real api.js on unix sockets (peernode.js); the phone listener runs
// the real tailnet guard with only the sign-in step stood in. No TCP listener, no passcode file, no secret-looking file (a stand-in name is added to the secret list for this run).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const doctypes = require('./doctypes');
const { fullNode } = require('./peernode');
const { tmp } = require('./peerkit');

const HELD = 'held-back-';
doctypes.SECRET_NAMES.push(new RegExp('^' + HELD));

const API = '/api/transcript-reader/';
const PNG = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000002000001e221bc330000000049454e44ae426082', 'hex');
const IDS = { scratch: 'aaaaaaaaaa', documents: 'bbbbbbbbbb', dotted: 'cccccccccc', held: 'dddddddddd', kept: 'eeeeeeeeee', html: 'ffffffffff', image: '1111111111' };

// A node with a phone listener, the files a conversation names, and those names in the build's listings (what the buttons under a reply open).
// The temp root is /tmp, as the server's own is, so the reader's out/ is inside what the computer may read and only the secret rule keeps it.
async function lab(t, env = {}) {
  const node = await fullNode(t, { phone: {}, env, tempRoots: ['/tmp'], files: { 'Documents/plan.md': '# A plan in Documents', 'workspace/p/inside.md': '# Inside the workspace', 'workspace/p/.notes/dotted.md': '# In a dot folder', ['Documents/' + HELD + 'note.md']: 'never shown' } });
  // The shape of a Claude Code session's scratchpad, under one of the node's temp folders.
  const scratch = path.join(node.base, 'tmp', 'claude-501', '-Users-someone-p', '99999999-0000-4000-8000-000000000000', 'scratchpad');
  fs.mkdirSync(scratch, { recursive: true });
  for (const [name, bytes] of [['note.md', '# A scratchpad note'], ['sketch.html', '<!doctype html><p>a sketch</p>'], ['square.png', PNG], ['run.py', 'print("made up")\n'], ['run-notes.txt', 'made up\n']]) fs.writeFileSync(path.join(scratch, name), bytes);
  fs.writeFileSync(path.join(node.outDir, 'live', 'kept.md'), 'the reader\'s own');
  const files = {
    scratch: path.join(scratch, 'note.md'), documents: path.join(node.home, 'Documents', 'plan.md'), dotted: path.join(node.home, 'workspace', 'p', '.notes', 'dotted.md'),
    inside: path.join(node.home, 'workspace', 'p', 'inside.md'), held: path.join(node.home, 'Documents', HELD + 'note.md'), kept: path.join(node.outDir, 'live', 'kept.md'),
    html: path.join(scratch, 'sketch.html'), image: path.join(scratch, 'square.png'),
  };
  fs.writeFileSync(path.join(node.outDir, 'live', 'md-files.json'), JSON.stringify(Object.fromEntries(['scratch', 'documents', 'dotted', 'held', 'kept'].map((k) => [IDS[k], files[k]]))));
  fs.writeFileSync(path.join(node.outDir, 'html-files.json'), JSON.stringify({ [IDS.html]: files.html }));
  fs.writeFileSync(path.join(node.outDir, 'image-files.json'), JSON.stringify({ [IDS.image]: files.image }));
  // The same request from the computer and from the phone.
  const both = async (route, body) => [await node.post(API + route, body), await node.phone.post(API + route, body)];
  // The same answer to both, and it is a 200.
  const alike = async (route, body) => {
    const [computer, phone] = await both(route, body);
    assert.equal(computer.status, 200, `${route} on the computer: ${computer.raw}`);
    assert.equal(phone.status, 200, `${route} on the phone: ${phone.raw}`);
    assert.deepEqual(phone.json, computer.json, route);
    return phone.json;
  };
  const refusedAlike = async (route, body, status, code) => {
    const [computer, phone] = await both(route, body);
    assert.deepEqual([computer.status, computer.json.code], [status, code], `${route} on the computer: ${computer.raw}`);
    assert.deepEqual([phone.status, phone.json.code], [status, code], `${route} on the phone: ${phone.raw}`);
  };
  return { node, scratch, files, both, alike, refusedAlike };
}

test('the files a conversation names open on the phone as on the computer: a scratchpad note, one in Documents, one in a dot folder, a page and a picture', async (t) => {
  const { node, alike, both } = await lab(t);
  for (const [name, text] of [['scratch', '# A scratchpad note'], ['documents', '# A plan in Documents'], ['dotted', '# In a dot folder']]) {
    assert.equal((await alike('md-open', { id: IDS[name] })).text, text, name);
  }
  for (const [route, id, type] of [['html-open', IDS.html, /^text\/html/], ['image-open', IDS.image, /^image\/png/]]) {
    const [computer, phone] = await both(route, { id });
    assert.deepEqual([computer.status, phone.status], [200, 200], `${route}: ${phone.raw}`);
    assert.deepEqual([phone.json.name, phone.json.size], [computer.json.name, computer.json.size]);
    const [seen, shown] = [await node.request(computer.json.url), await node.phone.request(phone.json.url)];
    assert.deepEqual([seen.status, shown.status], [200, 200], route + ' viewer');
    assert.match(shown.headers['content-type'], type);
    assert.ok(shown.bytes.equals(seen.bytes), route + ': the same bytes');
  }
});

test('Files > Folder on the phone is the computer\'s: any folder, any kind of file, the search and the pins', async (t) => {
  const { node, scratch, files, alike } = await lab(t);
  const listed = await alike('dir-list', { path: scratch });
  assert.deepEqual(listed.entries.map((e) => e.name), ['note.md', 'run-notes.txt', 'run.py', 'sketch.html', 'square.png']);
  assert.ok((await alike('dir-list', { path: '~' })).entries.some((e) => e.name === 'Documents'), '"~" is the home folder on the phone too');
  assert.deepEqual((await alike('dir-list', { path: path.dirname(files.dotted) })).entries.map((e) => e.name), ['dotted.md']);
  for (const [name, kind] of [['run.py', 'code'], ['run-notes.txt', 'text']]) {
    const chosen = await alike('dir-open', { path: path.join(scratch, name) });
    assert.equal(chosen.kind, kind);
    assert.ok((await alike('text-open', { id: chosen.id })).text.includes('made up'), name);
  }
  const chosen = await alike('dir-open', { path: files.scratch });
  assert.equal((await alike('md-open', { id: chosen.id })).text, '# A scratchpad note');
  const found = await alike('dir-find', { path: path.join(node.home, 'workspace'), q: 'dotted' });
  assert.deepEqual(found.results.map((r) => r.name), ['dotted.md'], 'the search enters a dot folder');
  const pinned = await node.phone.post(API + 'folder-pins', { op: 'add', path: scratch });
  assert.equal(pinned.status, 200, pinned.raw);
  const [computer, phone] = [await node.request(API + 'folder-pins'), await node.phone.request(API + 'folder-pins')];
  assert.deepEqual(phone.json, computer.json);
  assert.deepEqual(phone.json.pins.map((p) => p.state), ['ok']);
});

test('the phone is refused what the computer is refused: a path outside the home and temp folders, a file that may hold secrets, and the reader\'s own out/', async (t) => {
  const { files, both, alike, refusedAlike } = await lab(t);
  await refusedAlike('dir-list', { path: '/etc' }, 403, 'outside');
  await refusedAlike('dir-find', { path: '/etc', q: 'host' }, 403, 'outside');
  await refusedAlike('folder-pins', { op: 'add', path: '/etc' }, 403, 'outside');
  await refusedAlike('md-open', { id: IDS.held }, 403, 'secret');
  await refusedAlike('md-open', { id: IDS.kept }, 403, 'secret');
  for (const name of ['held', 'kept']) {
    const chosen = await alike('dir-open', { path: files[name] });
    assert.deepEqual([chosen.kind, chosen.why], ['note', 'secret'], name);
    const [computer, phone] = await both('text-open', { id: chosen.id });
    assert.deepEqual(phone.json, computer.json);
    assert.equal(phone.json.text, undefined, name + ': no contents');
  }
});

test('the two files the reader publishes its own route keys in (the Claude hook\'s and Conn\'s) are read by neither', async (t) => {
  // Made-up text in both, under a temp folder: what a test may write. The paths are the ones this reader was given.
  const route = path.join(tmp('pp-'), 'route-record.txt');
  const { node, alike, both } = await lab(t, { CONN_READER_CONN_FILE: route });
  for (const file of [route, path.join(node.base, 'perm-hook.json')]) {
    fs.writeFileSync(file, 'made up');
    const chosen = await alike('dir-open', { path: file });
    assert.deepEqual([chosen.kind, chosen.why], ['note', 'secret'], file);
    const [computer, phone] = await both('text-open', { id: chosen.id });
    assert.deepEqual(phone.json, computer.json);
    assert.equal(phone.json.text, undefined, file + ': no contents');
  }
});

test('CONN_READER_PHONE_ROOTS narrows the phone to the folders it names, with no dot names; @default is ~/workspace and the Firstmate data folders; the computer is as before', async (t) => {
  const { node, scratch, files, both } = await lab(t, { CONN_READER_PHONE_ROOTS: '@default' });
  for (const [route, body] of [['md-open', { id: IDS.scratch }], ['md-open', { id: IDS.documents }], ['md-open', { id: IDS.dotted }], ['html-open', { id: IDS.html }], ['image-open', { id: IDS.image }],
    ['dir-list', { path: scratch }], ['dir-open', { path: files.dotted }]]) {
    const [computer, phone] = await both(route, body);
    assert.equal(computer.status, 200, `${route} on the computer: ${computer.raw}`);
    assert.deepEqual([phone.status, phone.json.code], [403, 'outside'], `${route} on the phone: ${phone.raw}`);
  }
  const [, inside] = await both('dir-open', { path: files.inside });
  assert.equal(inside.status, 200, inside.raw);
  const home = await node.phone.post(API + 'dir-list', { path: '~' });
  assert.equal(home.json.path, fs.realpathSync(path.join(node.home, 'workspace')), '"~" is the first of the phone\'s folders');
});
