'use strict';

// What the tests of the peer lane and the link supervisor build on (peers.test.js, peerlane.test.js, peershape.test.js, setup/node/pair.test.js): a far node made of the real peer lane over a folder
// of made-up lite-page objects, on a unix socket under /tmp (a socket address holds at most about 100 bytes), and the pieces to wait for what a link does. No TCP listener of any kind, no
// secret-looking file, nothing outside /tmp/<prefix>*. Test support only: nothing in the reader loads this file.

const fs = require('fs');
const http = require('http');
const path = require('path');
const crypto = require('crypto');
const peerlane = require('./peerlane');

const A = 'aaaaaaaa-1111-4111-8111-111111111111';
const B = 'bbbbbbbb-2222-4222-8222-222222222222';
const C = 'cccccccc-3333-4333-8333-333333333333';

const tmp = (prefix = 'pk-') => fs.mkdtempSync(path.join('/tmp', prefix));
const sha = (bytes) => crypto.createHash('sha1').update(bytes).digest('hex').slice(0, 16);

// A conversation's object as the builder writes it (live/s/<id>.json): the turns, less the pane.
const turn = (input, reply, at = 1796637600) => ({ source: 'captain', kind: 'message', label: 'You', input, at, absorbed: false, uid: 't' + sha(input + at), tools: 0, notices: [], reply, reply_at: at + 5, narration: [], reply_words: String(reply).split(/\s+/).length, narration_words: 0, verdict: 'no-action', asks: [], ask_lines: [], reminder_lines: [], folded: false, answered_below: false });
const object = (id, turns = [turn('hello', 'hi there')], extra = {}) => ({ home: 'main', id, ids: [id], file: `/home/x/.claude/projects/-p/${id}.jsonl`, where: '/home/x/p', exchanges: turns, documents: {}, ...extra });

// Writes out/live/index.json and out/live/s/<id>.json for these conversations ({ id, object, order, pane }), as a build would.
function writeLive(outDir, conversations, { asOf = Date.now() / 1000 } = {}) {
  const live = path.join(outDir, 'live');
  fs.mkdirSync(path.join(live, 's'), { recursive: true });
  const entries = conversations.map((c, i) => {
    const bytes = Buffer.from(JSON.stringify(c.object));
    fs.writeFileSync(path.join(live, 's', c.id + '.json'), bytes);
    return { home: 'main', id: c.id, ids: [c.id], file: c.object.file, where: c.object.where, last: c.order || 1796637605 - i, order: c.order || 1796637605 - i, turns: c.object.exchanges ? c.object.exchanges.length : 0, needs: 0,
      pane: c.pane === undefined ? { herdr: 'work', label: 'alpha', pane: 'w1:p1', status: 'idle', title: 'Alpha work', live: false } : c.pane, reopened: false, object: `s/${c.id}.json`, stamp: sha(bytes) };
  });
  fs.writeFileSync(path.join(live, 'index.json'), JSON.stringify({ version: 1, live: true, as_of: asOf, conversations: entries, stars: [], documents: {}, weeks: {}, sheets: {}, closed: [] }));
  return entries;
}

// A far node: the peer lane over `outDir`, listening on a unix socket. `panes` is what the stand-in for Herdr's state says is running now ({ [session id]: { label, status, herdr } }).
async function farNode({ id = 'sigma', label = 'sigma-1', tier = 'shared', commit = 'f'.repeat(40), conversations = [{ id: A, object: object(A) }], pollMs = 30, pingMs = 80, dir = tmp('far-') } = {}) {
  const outDir = path.join(dir, 'out');
  writeLive(outDir, conversations);
  const socket = path.join(dir, 'peer.sock');
  const world = { panes: {}, requests: [], lane: null, server: null };
  const start = async () => {
    world.lane = peerlane.create({ machine: { id, label, tier }, commit, outDir, state: async () => ({ panes: world.panes }), pollMs, pingMs });
    world.server = http.createServer((req, res) => { world.requests.push(`${req.method} ${req.url}`); world.lane.handle(req, res); });
    await new Promise((resolve, reject) => { world.server.once('error', reject); world.server.listen(socket, () => { fs.chmodSync(socket, 0o600); resolve(); }); });
  };
  const stop = async () => {
    if (!world.server) return;
    world.lane.close();
    world.server.closeAllConnections();
    await new Promise((resolve) => world.server.close(() => resolve()));
    world.server = null;
    try { fs.unlinkSync(socket); } catch { /* gone */ }
  };
  await start();
  return Object.assign(world, { dir, outDir, socket, stop, start, write: (list, options) => writeLive(outDir, list, options), id, label, tier });
}

// A stand-in far node that answers what a test tells it to, to show what a hostile or an older node does: handler(req, res) is called for every request.
async function stubNode(handler, dir = tmp('stub-')) {
  const socket = path.join(dir, 'peer.sock');
  const server = http.createServer(handler);
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(socket, () => resolve()); });
  return { dir, socket, server, stop: async () => { server.closeAllConnections(); await new Promise((resolve) => server.close(() => resolve())); } };
}

async function until(check, { ms = 8000, step = 20, what = 'the condition' } = {}) {
  const end = Date.now() + ms;
  let last;
  for (;;) {
    try { last = await check(); if (last) return last; } catch (error) { last = error; }
    if (Date.now() > end) throw new Error(`Timed out waiting for ${what}${last instanceof Error ? ': ' + last.message : ''}`);
    await new Promise((resolve) => setTimeout(resolve, step));
  }
}

module.exports = { A, B, C, tmp, sha, turn, object, writeLive, farNode, stubNode, until };
