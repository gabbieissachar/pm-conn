'use strict';

// The open asks of other machines, and the read marks on them (slice S3, README "Send and files across machines", "Open asks of another machine").
//
// Conn reads the asks of the Mac's own panes from one of two places: the reader's `open-asks` route (through its web view, with the page's token) and, once the store's feed is switched on
// (ROADMAP N100), a file beside the store's database, `open-asks.json`, together with the store's read marks. Neither holds a pane of another machine: the store derives asks for this Mac's
// sessions only (of another machine it holds pulled logs, with no pane), and the route answers for this node's own Herdr. Putting another machine's asks into either
// would also spoil the three-day parity check that compares the store's asks with the reader's own glance feed (the roadmap-fit report, section 4).
// So the asks of other machines have a place of their own, written by this node:
//
//   route  GET  /api/transcript-reader/peer-asks        { generated_at, machines: [{ id, label, status, since }], asks: [{ machine, ...the open-asks entry }], marks: [...] }
//          POST /api/transcript-reader/peer-asks-mark   { key, state: "read" | "unread" }  one mark, by the key below
//   file   <out>/peer-asks.json                         the same answer as a file, rewritten when it changes (owner-only), for a client that holds no page and no token
//
// An ask's key is `<machine>\u001f<herdr session>\u001f<pane>\u001f<turn>`: the open-asks key Conn already makes (`OpenAsk.readKey`: herdr, pane and the asking turn), with the machine in front, so
// it can never be the key of an ask of this machine, and a mark of one machine's ask is never read as another's. The marks of these keys are kept by this node, in a file of its own
// (<out>/peer-asks-marks.json, owner-only), and never written to the store's spool: the store's marks table is the Mac's. A client joins an ask to a row by (machine, herdr, pane), the same
// join it makes for the Mac's own asks with the machine added; until Conn lists another machine's panes there is no row to join to, and the page's own "needs you" marks (the index's
// `needs`) already show the count.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const KEY_RE = /^[a-z][a-z0-9-]{0,15}\u001f[^\u0000\u001f]{0,100}\u001f[^\u0000\u001f]{1,40}\u001f[^\u0000\u001f]{1,80}$/;
const MAX_MARKS = 400;
const MAX_AGE_S = 30 * 24 * 3600;

class MarkError extends Error {
  constructor(message, status = 400, code = 'error') { super(message); this.status = status; this.code = code; }
}

function writePrivate(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const partial = `${file}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.partial`;
  const fd = fs.openSync(partial, 'w', 0o600);
  try { fs.writeSync(fd, text); fs.fchmodSync(fd, 0o600); } finally { fs.closeSync(fd); }
  fs.renameSync(partial, file);
}

// create({ file, now }) -> { marks(), set(key, state, device) }
function create({ file, now = Date.now }) {
  let marks = [];
  try {
    const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (saved && Array.isArray(saved.marks)) marks = saved.marks.filter((m) => m && KEY_RE.test(m.key) && (m.state === 'read' || m.state === 'unread') && Number.isFinite(m.at));
  } catch { marks = []; }

  function prune() {
    const floor = now() / 1000 - MAX_AGE_S;
    marks = marks.filter((m) => m.at >= floor).sort((a, b) => b.at - a.at).slice(0, MAX_MARKS);
  }
  prune();

  // One mark: the later time wins, as the store's does.
  function set(body) {
    for (const key of Object.keys(body)) if (!['key', 'state'].includes(key)) throw new MarkError('Unknown field.');
    if (typeof body.key !== 'string' || !KEY_RE.test(body.key)) throw new MarkError('Invalid ask key.');
    if (body.state !== 'read' && body.state !== 'unread') throw new MarkError('Invalid state.');
    const at = now() / 1000;
    marks = marks.filter((m) => m.key !== body.key);
    marks.push({ key: body.key, state: body.state, at, device: 'mac' });
    prune();
    writePrivate(file, JSON.stringify({ version: 1, marks }));
    return marks.slice();
  }
  return { marks: () => marks.slice(), set };
}

// The answer of the route and the content of the file: the asks of every machine that has some, each tagged with its machine, the machines' states, and the marks.
function feed({ machines, asks, marks, now = Date.now }) {
  return {
    source: 'peers', generated_at: new Date(now()).toISOString(), heartbeat_at: Math.floor(now() / 1000),
    machines,
    asks: asks.map((ask) => ({ machine: ask.machine, pane_id: ask.pane_id, herdr: ask.herdr || null, session: ask.session, message: ask.message === undefined ? null : ask.message, lines: ask.lines || [], at: ask.at, tags: ask.tags || [], older: Boolean(ask.older), key: [ask.machine, ask.herdr || '', ask.pane_id, ask.message || (ask.at ? 't' + Math.floor(Date.parse(ask.at) / 1000) : 's' + ask.session)].join('\u001f') })),
    marks,
  };
}

module.exports = { create, feed, writePrivate, MarkError, KEY_RE };
