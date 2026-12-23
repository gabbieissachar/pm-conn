'use strict';

// The peer lane: what a node answers to another machine's node (the spec's 2.1 "Peer lane"; README "One list").
//
// It is a third kind of listener, beside loopback and tailnet: a unix socket in an owner-only folder (setup/node/unix-listen.js), served by the same process as the
// reader and reading the same out/ folder, but with routes of its own under /peer/v1/ (never the page's /api/transcript-reader/ routes, so no route of the page is reachable
// from a link and none of the page's own checks is skipped). The routes are named as the store API names its own (api.js README, "The store API"), so that the store can
// become the source later without the link changing; what they carry is the lite page's, because that is what the page draws (the roadmap-fit report, section 3).
//
//   GET  /peer/v1/hello                  { api, machine: { id, label, tier }, commit, started, now, token, caps }   no token needed: this hands it out
//   GET  /peer/v1/sessions               { api, machine, as_of, rev, kept, sessions: [{ id, ids, home, where, file, last, order, turns, needs, reopened, stamp, bytes, pane, sheet? }], closed: [{ id, label, title, at }] }
//   GET  /peer/v1/sessions/<id>/turns    the conversation's object (out/live/s/<id>.json), as bytes, with x-peer-stamp: the hash of those bytes
//   GET  /peer/v1/sessions/<id>/sheet    the conversation's answer sheet (out/live/a/<id>.json), answered the same way; a list entry has `sheet: { stamp, list }` when there is one
//   GET  /peer/v1/stream                 Server-Sent Events: `hello` (rev), `list` (rev) when the list changed, `ping` every 10 s
//   POST /peer/v1/do/<op>                S3: one action of this node on its own sessions and files (send, upload, dir-list, dir-open, dir-find, text-open, md-open, html-open, image-open, pins,
//                                        stars, folder-pins, hidden, permission-answer, reopen, close, steps, find, and "phone-" and a file or folder-pins op for a phone on the asking node): the op must be one the node registered, the body is JSON and capped per op, the answer { status: "ok", result: {...} } or
//                                        { status: "error", code, message } (the result is the action's own answer, which may have a `status` of its own)
//   GET  /peer/v1/read/<name>            S3: one reading (asks, permissions, pins, stars, folder-pins, hidden, phone-folder-pins), answered the same way
//   GET  /peer/v1/view/<key>/<name...>   S3: the bytes of a file a view (html-open, image-open) opened, as they are on disk now; the type and the policy it is shown under are the asker's, never this node's
// Every route but hello needs the token hello gave, in x-peer-token. The token is made when the server starts and kept in memory only: a restarted node has a new one, which is
// how a link learns the node was restarted (its next call is refused 403 and it asks hello again; that refusal comes before anything ran, so asking again is safe).
//
// The guard (the socket is the first one: the kernel lets only the owner connect, so everything here is a second line):
//   - GET, and POST only to do/<op>; a path of this lane and nothing else; a request that carries a browser's headers (Origin, Referer, Sec-Fetch-*) is refused, because no browser can open a unix
//     socket, so whatever sends them is something relaying a page's request;
//   - a POST needs a JSON content type and stays under its op's size; an op nobody registered is a 404, so the lane cannot do what api.js did not hand it;
//   - the token compared in constant time;
//   - ids are the session ids of this node's own list and nothing else is opened: the routes read out/live/s/<id>.json and out/live/a/<id>.json for an id the index lists, never a path the caller gives.
// The ops run what the page's own routes run, as the owner (the laptop's scope: under the home and temp folders, secret kinds never opened): this lane is the owner's own other machine.
// The "phone-" ops and reading are what a phone on that machine asks: api.js runs them under this node's own phone scope (phonescope.js).
// Answers carry no cookie and no CORS header.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { PEER_API, MAX_CLOSED } = require('./peershape');

const PREFIX = '/peer/v1/';
const SESSION_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const BROWSER_HEADERS = ['origin', 'referer', 'sec-fetch-site', 'sec-fetch-mode', 'sec-fetch-dest', 'sec-fetch-user'];
const MAX_OBJECT_BYTES = 40 * 1024 * 1024;
const LIST_TTL_MS = 800;
const OP_RE = /^[a-z][a-z-]{1,24}$/;
// What a node says of an operation it did not register. An asking node tells an older copy by it (api.js, the phone's file operations).
const UNKNOWN_OP = 'This node does not do that.';
const MAX_VIEW_BYTES = 40 * 1024 * 1024;
// The answer sheets' picker lines travel in the list, which the near node refuses past peershape.MAX_LIST_BYTES: each conversation sends its newest lines, their titles cut, and all of them
// together stay under this (the index is newest first, so what is past it is the oldest conversations').
const SHEET_LINES = 20;
const SHEET_TITLE = 160;
const SHEET_LINES_BYTES = 768 * 1024;

const sha = (bytes) => crypto.createHash('sha1').update(bytes).digest('hex').slice(0, 16);

// create({ machine: { id, label, tier }, commit, outDir, state: async () => ({ panes }), now, pollMs, pingMs, caps, kept, actions, reads, view }) -> { handle(req, res), close(), token, list() }
//   caps     what the node can do beyond the list (peershape.CAPS), told in hello
//   kept     () -> { pins, stars, folderpins, hidden, permissions } the revisions of what the node keeps for its own sessions: a change of one is a change of the list
//   actions  { [op]: { limit, run: async (body) => object } }, reads { [name]: async () => object }: what api.js hands the lane; throw an error with status, code and message to refuse
//   view     async (key, parts) -> { status: 200, bytes } | { status: 404 | 413 }; parts are the decoded path segments below the key
function create({ machine, commit = null, outDir, state = null, now = Date.now, pollMs = 2000, pingMs = 10000, caps = [], kept = null, actions = {}, reads = {}, view = null }) {
  if (!machine || !machine.id) throw new Error('A peer lane needs a machine id');
  const token = crypto.randomBytes(32).toString('hex');
  const tokenBytes = Buffer.from(token);
  const started = now() / 1000;
  const liveDir = path.join(outDir, 'live');

  const json = (res, status, body) => {
    const text = JSON.stringify(body);
    res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
    res.end(text);
  };
  const fail = (res, status, code, message) => json(res, status, { status: 'error', code, message });
  // Compared as digests, so that a header with bytes above 0x7f (one character for Node's parser, two bytes in UTF-8) can never reach timingSafeEqual with a length it throws on
  // (the same rule as connroute.js).
  const digest = (text) => crypto.createHash('sha256').update(text, 'utf8').digest();
  const tokenDigest = digest(token);
  // An error an action throws: its own status, code and sentence when it has them (api.js RequestError), else a plain internal error that says nothing of the node.
  const failWith = (res, error) => {
    if (error && Number.isInteger(error.status) && error.status >= 400 && error.status < 600 && typeof error.code === 'string' && typeof error.message === 'string') fail(res, error.status, error.code, error.message);
    else fail(res, 500, 'internal', 'Unexpected error.');
  };
  const tokenOk = (req) => {
    const given = req.headers['x-peer-token'];
    return typeof given === 'string' && crypto.timingSafeEqual(digest(given), tokenDigest);
  };

  function readIndex() {
    try { return JSON.parse(fs.readFileSync(path.join(liveDir, 'index.json'), 'utf8')); } catch { return null; }
  }

  // The list as it is now: the build's index (what each conversation is) with each pane as Herdr shows it now (whether it runs, and what it is doing).
  let cached = null;
  async function compute() {
    // The server is asked first, built or not: a read by a linked machine is what makes it list its live panes' sessions (api.js adoptForLink), a node's first build included.
    let panes = {}, focused = null;
    if (state) { try { const said = (await state()) || {}; panes = said.panes || {}; focused = said.focus || null; } catch { panes = {}; } }
    // Where this node's Herdr is, for a near page that follows it. Only what that page reads of it.
    const focus = focused ? { seq: focused.seq, session_id: SESSION_ID_RE.test(focused.session_id || '') ? focused.session_id : null, label: focused.label, readable: Boolean(focused.readable) } : null;
    const index = readIndex();
    if (!index || !Array.isArray(index.conversations)) return { as_of: 0, sessions: [], rev: sha('empty') };
    const sessions = [];
    const sheets = index.sheets && typeof index.sheets === 'object' ? index.sheets : {};
    let sheetBytes = 0;
    const sheetOf = (id) => {
      const found = Object.hasOwn(sheets, id) ? sheets[id] : null;
      if (!found || typeof found.stamp !== 'string' || !Array.isArray(found.list)) return null;
      const lines = [...found.list].sort((a, b) => ((b && b.at) || 0) - ((a && a.at) || 0)).slice(0, SHEET_LINES)
        .map((line) => ({ at: line && line.at, open: line && line.open, title: String((line && line.title) || '').slice(0, SHEET_TITLE) }));
      const size = Buffer.byteLength(JSON.stringify(lines));
      if (sheetBytes + size > SHEET_LINES_BYTES) return null;
      sheetBytes += size;
      return { stamp: found.stamp, list: lines };
    };
    for (const conv of index.conversations) {
      if (!conv || typeof conv.id !== 'string' || !SESSION_ID_RE.test(conv.id) || typeof conv.stamp !== 'string') continue;
      let bytes = 0;
      try { bytes = fs.statSync(path.join(liveDir, 's', conv.id + '.json')).size; } catch { continue; }   // an object that is not there is not offered
      const running = panes[conv.id];
      const built = conv.pane && typeof conv.pane === 'object' ? conv.pane : null;
      const pane = running ? { label: running.label, title: built ? built.title : undefined, herdr: running.herdr, pane: built ? built.pane : undefined, status: running.status, live: true }
        : built ? { label: built.label, title: built.title, herdr: built.herdr, pane: built.pane, status: built.status, live: false } : null;
      const sheet = sheetOf(conv.id);
      // What it runs on (the message bar's chip): the log's model and folder, and the folder of the process in its running pane when there is one.
      const runsOn = { ...(conv.runs_on && typeof conv.runs_on === 'object' ? conv.runs_on : {}), ...(running && running.folder ? { folder: running.folder } : {}) };
      sessions.push({ id: conv.id, ids: Array.isArray(conv.ids) ? conv.ids : [conv.id], home: conv.home, where: conv.where, file: conv.file, last: conv.last, order: conv.order,
        turns: conv.turns, needs: conv.needs, reopened: Boolean(conv.reopened), stamp: conv.stamp, bytes, pane, ...(sheet ? { sheet } : {}), ...(Object.keys(runsOn).length ? { runs_on: runsOn } : {}) });
    }
    // The panes that closed here and can be opened again (the index's own list, less what is listed).
    const listed = new Set(sessions.flatMap((s) => [s.id, ...s.ids]));
    const closed = (Array.isArray(index.closed) ? index.closed : []).filter((c) => c && typeof c.id === 'string' && SESSION_ID_RE.test(c.id) && !listed.has(c.id))
      .slice(0, MAX_CLOSED).map((c) => ({ id: c.id, label: c.label, title: c.title, at: c.at }));
    // What a change of the list is: a build (as_of), a conversation that changed (stamp), a pane that started, stopped or moved to another state, the closed panes, something this node keeps for its sessions
    // (a pin, a star, a pinned folder, a permission ask) that changed, or its Herdr's focus moved: the near node learns of it as it learns of a new reply.
    let now_kept = null;
    if (kept) { try { now_kept = kept(); } catch { now_kept = null; } }
    const rev = sha(JSON.stringify([index.as_of, sessions.map((s) => [s.id, s.stamp, s.pane && [s.pane.live, s.pane.status, s.pane.label], s.sheet && s.sheet.stamp, s.runs_on]), now_kept, closed.map((c) => c.id), focus && [focus.seq, focus.session_id]]));
    return { as_of: Number(index.as_of) || 0, sessions, rev, kept: now_kept, closed, focus };
  }
  async function list() {
    if (cached && now() - cached.at < LIST_TTL_MS) return cached.promise;
    const promise = compute();
    cached = { at: now(), promise };
    promise.catch(() => { if (cached && cached.promise === promise) cached = null; });
    return promise;
  }

  function hello(res) {
    json(res, 200, { status: 'ok', api: PEER_API, machine: { id: machine.id, label: machine.label || machine.id, tier: machine.tier }, commit, started, now: now() / 1000, token, caps });
  }

  async function sessions(res) {
    const found = await list();
    json(res, 200, { status: 'ok', api: PEER_API, machine: { id: machine.id, label: machine.label || machine.id, tier: machine.tier }, as_of: found.as_of, rev: found.rev, sessions: found.sessions, closed: found.closed || [], ...(found.kept ? { kept: found.kept } : {}), ...(found.focus ? { focus: found.focus } : {}) });
  }

  // One of a listed conversation's two objects: `s`, its turns, or `a`, its answer sheet.
  function object(res, id, folder) {
    if (!SESSION_ID_RE.test(id)) { fail(res, 404, 'not_found', 'No such session.'); return; }
    const index = readIndex();
    if (!index || !Array.isArray(index.conversations) || !index.conversations.some((c) => c && c.id === id)) { fail(res, 404, 'not_found', 'No such session.'); return; }
    if (folder === 'a' && !(index.sheets && Object.hasOwn(index.sheets, id))) { fail(res, 404, 'not_found', 'That conversation has no answer sheet.'); return; }
    const file = path.join(liveDir, folder, id + '.json');
    let stat;
    try { stat = fs.statSync(file); } catch { fail(res, 404, 'not_built', 'Not built yet.'); return; }
    if (!stat.isFile() || stat.size > MAX_OBJECT_BYTES) { fail(res, stat.isFile() ? 413 : 404, 'too_big', 'That conversation is too big to send.'); return; }
    fs.readFile(file, (error, bytes) => {
      if (error) { fail(res, 404, 'not_built', 'Not built yet.'); return; }
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'X-Peer-Stamp': sha(bytes) });
      res.end(bytes);
    });
  }

  // ----------------------------------------------------------------------------------------------- what the node is asked to do (S3)
  // A POST body: JSON, an object, at most `limit` bytes. The action runs whether or not the asker is still there (a link cut after the request was written leaves the work to finish: what it
  // did is told by the next call, the ledger of a Send, never guessed).
  function readBody(req, limit) {
    return new Promise((resolve, reject) => {
      let size = 0, done = false;
      const chunks = [];
      req.on('data', (chunk) => {
        if (done) return;
        size += chunk.length;
        if (size > limit) { done = true; reject({ status: 413, code: 'too_big', message: 'That request is bigger than this node takes.' }); return; }
        chunks.push(chunk);
      });
      req.on('end', () => {
        if (done) return;
        done = true;
        try {
          const value = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
          if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('not an object');
          resolve(value);
        } catch { reject({ status: 400, code: 'bad_request', message: 'Invalid JSON body.' }); }
      });
      req.on('error', () => { if (!done) { done = true; reject({ status: 400, code: 'bad_request', message: 'Request failed.' }); } });
    });
  }
  async function act(req, res, op) {
    const action = Object.hasOwn(actions, op) ? actions[op] : null;
    if (!action) { req.resume(); fail(res, 404, 'not_found', UNKNOWN_OP); return; }
    if (String(req.headers['content-type'] || '').split(';')[0].trim().toLowerCase() !== 'application/json') { req.resume(); fail(res, 415, 'bad_request', 'JSON body required.'); return; }
    let body;
    try { body = await readBody(req, action.limit || 16 * 1024); } catch (error) { failWith(res, error); return; }
    let result;
    try { result = await action.run(body); } catch (error) { failWith(res, error); return; }
    finally { cached = null; }   // what the action changed is in the next list read, not one made before it
    json(res, 200, { status: 'ok', result: result || {} });
  }
  async function read(res, name) {
    const reader = Object.hasOwn(reads, name) ? reads[name] : null;
    if (!reader) { fail(res, 404, 'not_found', 'This node does not read that.'); return; }
    let result;
    try { result = await reader(); } catch (error) { failWith(res, error); return; }
    json(res, 200, { status: 'ok', result: result || {} });
  }
  async function viewBytes(res, key, parts) {
    if (!view) { fail(res, 404, 'not_found', 'This node shows no files.'); return; }
    let found;
    try { found = await view(key, parts); } catch { found = { status: 404 }; }
    if (!found || found.status !== 200 || !Buffer.isBuffer(found.bytes) || found.bytes.length > MAX_VIEW_BYTES) { fail(res, found && found.status === 413 ? 413 : 404, found && found.status === 413 ? 'too_big' : 'not_found', 'Not found.'); return; }
    res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
    res.end(found.bytes);
  }

  // ----------------------------------------------------------------------------------------------- the stream
  // Each client with the revision its own last hello or list event told it (undefined until its hello is sent).
  const clients = new Map();
  let timer = null, lastPing = 0;
  const send = (res, event, data) => { try { res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`); } catch { /* the close handler drops it */ } };
  async function tick() {
    if (!clients.size) return;
    let found;
    try { found = await list(); } catch { return; }
    const due = now() - lastPing >= pingMs;
    let spoke = false;
    for (const [client, told] of clients) {
      if (told === undefined) continue;
      if (told !== found.rev) { clients.set(client, found.rev); send(client, 'list', { rev: found.rev, as_of: found.as_of }); spoke = true; }
      else if (due) { send(client, 'ping', { at: now() / 1000 }); spoke = true; }
    }
    if (spoke) lastPing = now();
  }
  async function stream(req, res) {
    // identity: compress.js leaves an answer that names an encoding alone, and a stream must not wait for a compressor's buffer to fill
    res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Encoding': 'identity', 'X-Content-Type-Options': 'nosniff' });
    if (res.socket) { res.socket.setNoDelay(true); res.socket.setKeepAlive(true, 15000); }
    clients.set(res, undefined);
    res.on('close', () => { clients.delete(res); if (!clients.size && timer) { clearInterval(timer); timer = null; } });
    let found = null;
    try { found = await list(); } catch { /* hello below goes without a rev */ }
    send(res, 'hello', { api: PEER_API, rev: found ? found.rev : null, as_of: found ? found.as_of : 0 });
    if (clients.has(res)) clients.set(res, found ? found.rev : null);
    lastPing = now();
    if (!timer) { timer = setInterval(() => { tick(); }, pollMs); if (timer.unref) timer.unref(); }
  }

  // Returns true when the request belongs to the lane (and is handled here).
  function handle(req, res) {
    let url;
    try { url = new URL(req.url, 'http://peer'); } catch { fail(res, 400, 'bad_request', 'Bad request.'); return true; }
    if (!url.pathname.startsWith(PREFIX)) { fail(res, 404, 'not_found', 'Not found.'); return true; }
    const route = url.pathname.slice(PREFIX.length);
    const doing = req.method === 'POST' && /^do\/[a-z][a-z-]*$/.test(route);
    if (req.method !== 'GET' && !doing) { req.resume(); fail(res, 405, 'not_allowed', 'GET, or POST to do/<op>.'); return true; }
    if (BROWSER_HEADERS.some((name) => req.headers[name] !== undefined)) { req.resume(); fail(res, 403, 'refused', 'A peer is not a browser.'); return true; }
    if (route === 'hello' && !doing) { hello(res); return true; }
    if (!tokenOk(req)) { req.resume(); fail(res, 403, 'bad_token', 'The peer token is missing or is not this start\'s: ask hello again.'); return true; }
    let match;
    if (doing) { const op = route.slice(3); if (OP_RE.test(op)) act(req, res, op).catch(() => fail(res, 500, 'internal', 'Unexpected error.')); else fail(res, 404, 'not_found', 'Not found.'); return true; }
    if ((match = /^read\/([a-z][a-z-]*)$/.exec(route))) { read(res, match[1]).catch(() => fail(res, 500, 'internal', 'Unexpected error.')); return true; }
    if ((match = /^view\/([A-Za-z0-9_-]{8,80})\/(.{1,2000})$/.exec(route))) {
      // The path inside the view: segments of one name each (the page's own routes check the same: no empty, dot, or encoded slash segment).
      let parts = null;
      try { parts = match[2].split('/').map(decodeURIComponent); } catch { parts = null; }
      if (!parts || !parts.every((part) => part && part !== '.' && part !== '..' && !/[\\/\u0000]/.test(part))) { fail(res, 404, 'not_found', 'Not found.'); return true; }
      viewBytes(res, match[1], parts).catch(() => fail(res, 404, 'not_found', 'Not found.'));
      return true;
    }
    if (route === 'sessions') { sessions(res).catch(() => fail(res, 500, 'internal', 'Unexpected error.')); return true; }
    if ((match = /^sessions\/([^/]+)\/(turns|sheet)$/.exec(route))) { object(res, match[1], match[2] === 'sheet' ? 'a' : 's'); return true; }
    if (route === 'stream') { stream(req, res); return true; }
    fail(res, 404, 'not_found', 'Not found.');
    return true;
  }

  function close() {
    if (timer) clearInterval(timer);
    timer = null;
    for (const client of clients.keys()) { try { client.end(); } catch { /* gone */ } }
    clients.clear();
  }

  return { handle, close, token, list, PREFIX };
}

module.exports = { create, PREFIX, UNKNOWN_OP, sha };
