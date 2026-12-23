'use strict';

// The reader's route for Conn (ROADMAP N114): `GET /api/transcript-reader/conn/<name>`, read only, for the native reader in Conn.
//
// Conn is not a browser. It used to read the reader the way a page does, with the per-start page token taken out of the lite page. This route gives it
// a door of its own, like the permission hook has (permissions.js): at start the reader makes a random key, writes `{ version, port, key, pid, started }` to
// an owner-only file, and serves the names in TABLE below to a request that carries the key in `x-transcript-reader-conn`. The key opens this route and nothing else.
//
// A request is refused, in this order: not the loopback listener (403, the tailnet listeners never serve it); not GET (405); a Host that is not loopback on the served
// port (403); any Origin or Sec-Fetch-* header, which a browser always sends and Conn never does (403); a missing or wrong key (403, a constant-time compare); a name that
// is not in TABLE, or an id that is not a plain id (404). Nothing here writes to the reader, and nothing here holds an answer's logic: api.js passes the functions that
// make each answer, the same ones the page's routes call.
//
// The module touches no file and no listener of its own: the file is written through `publishFile`, which api.js gives the real one and a test gives a recorder.

const crypto = require('crypto');

const ROUTE = '/api/transcript-reader/conn/';
const HEADER = 'x-transcript-reader-conn';
const ID = '[A-Za-z0-9_-]{1,64}';
const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]']);
const VERSION = 1;

// Every name the route serves, and the key of the reader function that answers it (see `readers` in makeConnRoute). Nothing outside this table is reachable.
// The one far name is S1's own (README "One list"): a conversation of another machine, live/m/<machine>/s/<id>.json, the same rule as PEER_OBJECT_RE in api.js (a test holds the two
// together). A far name has an `s/` conversation and nothing else: no index, no n/ or a/ object, no other segment.
const MACHINE = '[a-z][a-z0-9-]{0,15}';
const OBJECT_RE = new RegExp(`^live/(?:index|[san]/${ID}|m/${MACHINE}/s/${ID})\\.json$`);
const NAMES = new Set(['steps', 'open-asks', 'registered-sessions', 'pins', 'stars', 'hidden', 'reply-queue', 'state', 'ping']);

// What a request names: { kind: 'object', name } for a lite page object, { kind: 'route', name } for a route, or null.
function parseName(name) {
  if (typeof name !== 'string') return null;
  if (OBJECT_RE.test(name)) return { kind: 'object', name: name.slice('live/'.length) };
  if (NAMES.has(name)) return { kind: 'route', name };
  return null;
}

function json(res, status, body) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(JSON.stringify(body));
}
const refuse = (res, status, code, message) => json(res, status, { status: 'error', code, message });

// port: the port the reader serves on. file: where the record goes (a path, or '' for none). readers: { object(name) -> Promise<Buffer|null>, steps(conv), openAsks(),
// registeredSessions(), pins(), stars(), hidden(), replyQueue(), state() }, each resolving to what the page's route would send (an object for the routes, bytes for a lite object).
// publishFile(path, text, mode) writes the record; unpublishFile(path, key) blanks it if it still holds this key. random(bytes) makes the key.
function makeConnRoute({ port, file = '', readers, publishFile, unpublishFile, random = (bytes) => crypto.randomBytes(bytes), now = () => Date.now(), pid = process.pid } = {}) {
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('the Conn route needs the served port');
  const key = random(32).toString('hex');
  // Compared as digests, so that a header with bytes above 0x7f (one character for Node's parser, two bytes in UTF-8) can never reach timingSafeEqual with a length it throws on.
  const digest = (text) => crypto.createHash('sha256').update(text, 'utf8').digest();
  const keyDigest = digest(key);
  const keyMatches = (candidate) => typeof candidate === 'string' && crypto.timingSafeEqual(digest(candidate), keyDigest);

  const match = (pathname) => typeof pathname === 'string' && pathname.startsWith(ROUTE);

  // The request, already known to be for this route: answers it. `listener` is 'loopback' for the laptop's own listener.
  async function handle(req, res, listener, url) {
    if (listener !== 'loopback') { refuse(res, 403, 'refused', 'Not served here.'); return; }
    if (req.method !== 'GET') { refuse(res, 405, 'not_allowed', 'GET only.'); return; }
    const host = String(req.headers.host || '').toLowerCase();
    const at = host.lastIndexOf(':');
    if (at < 0 || !LOOPBACK_HOSTS.has(host.slice(0, at)) || host.slice(at + 1) !== String(port)) { refuse(res, 403, 'refused', 'Host not allowed for this route.'); return; }
    if (req.headers.origin !== undefined || Object.keys(req.headers).some((name) => name.startsWith('sec-fetch-'))) { refuse(res, 403, 'refused', 'Not for a page.'); return; }
    if (!keyMatches(req.headers[HEADER])) { refuse(res, 403, 'refused', 'Missing or invalid key.'); return; }
    const named = parseName(url.pathname.slice(ROUTE.length));
    if (!named) { refuse(res, 404, 'not_found', 'Not found.'); return; }
    try {
      if (named.kind === 'object') {
        const got = await readers.object(named.name);
        // A reader answers bytes, or { bytes, cachedAt } for a far conversation read from the copy kept from before: the page's route says so in x-peer-cached, and so does this one.
        const body = got && !Buffer.isBuffer(got) && !(got instanceof Uint8Array) ? got.bytes : got;
        if (!body) { refuse(res, 404, 'not_built', 'Not built yet.'); return; }
        const kept = got && got.cachedAt !== undefined && Number.isFinite(got.cachedAt) ? { 'X-Peer-Cached': String(Math.round(got.cachedAt)) } : {};
        res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', ...kept });
        res.end(body);
        return;
      }
      if (named.name === 'ping') { json(res, 200, { status: 'ok', route: 'conn', version: VERSION }); return; }
      if (named.name === 'steps') {
        const conv = url.searchParams.get('conv') || '';
        if (!new RegExp(`^${ID}$`).test(conv)) { refuse(res, 400, 'bad_request', 'Invalid conversation.'); return; }
        json(res, 200, { status: 'ok', outputs: await readers.steps(conv) });
        return;
      }
      const method = { 'open-asks': 'openAsks', 'registered-sessions': 'registeredSessions', pins: 'pins', stars: 'stars', hidden: 'hidden', 'reply-queue': 'replyQueue', state: 'state' }[named.name];
      json(res, 200, { status: 'ok', ...(await readers[method]()) });
    } catch (error) {
      // A reader's own refusal (the page's routes answer these the same way: a RequestError has a status and a code) is passed on, and so is a far conversation that cannot be had now
      // (503, a code that starts with peer_: its machine does not answer, or needs an update); anything else is a plain 500 that says nothing.
      const own = error && Number.isInteger(error.status) && typeof error.code === 'string'
        && ((error.status >= 400 && error.status < 500) || (error.status === 503 && /^peer_[a-z_]{1,40}$/.test(error.code)));
      if (res.headersSent) res.end();
      else if (own) refuse(res, error.status, error.code, String(error.message || 'Refused.'));
      else refuse(res, 500, 'internal', 'Unexpected error.');
    }
  }

  // The record Conn reads. A file that cannot be written is not a reason to stop the reader: Conn then finds no key and reads with the page token.
  function publish() {
    if (!file || !publishFile) return false;
    try { publishFile(file, JSON.stringify({ version: VERSION, port, key, pid, started: Math.floor(now() / 1000) }), 0o600); return true; } catch { return false; }
  }
  function unpublish() {
    if (!file || !unpublishFile) return;
    try { unpublishFile(file, key); } catch { /* nothing of this server's is there */ }
  }

  return { key, match, handle, publish, unpublish, file };
}

const defaultFile = (env = process.env, home = require('os').homedir()) => env.CONN_READER_CONN_FILE || require('path').join(home, '.config', 'conn-transcript-reader', 'conn-route.json');

// The real writer and blanker, made from an fs so that a test can hand in a recording stand-in and write no file: the folder at 0700, a temp file at 0600 renamed
// over the record (as permissions.js publishHook does). The blanker empties the record only when it still holds this reader's key (a newer reader's is left alone).
function makeFileWriters(fs, path = require('path')) {
  return {
    writeOwnerOnly(file, text, mode = 0o600) {
      fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
      const temp = file + '.' + process.pid + '.tmp';
      fs.writeFileSync(temp, text, { mode });
      fs.renameSync(temp, file);
    },
    blankIfKey(file, key) {
      const current = JSON.parse(fs.readFileSync(file, 'utf8'));
      if (current && current.key === key) fs.writeFileSync(file, JSON.stringify({ version: VERSION, port: 0, key: '', pid: 0, started: 0 }), { mode: 0o600 });
    },
  };
}

module.exports = { makeConnRoute, makeFileWriters, defaultFile, parseName, ROUTE, HEADER, NAMES, VERSION };
